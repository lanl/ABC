#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f $SRC/CMakeLists.txt && -f $SRC/truchas/CMakeLists.txt ]]; then SRC=$SRC/truchas; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

# Chaco is not part of the TPL stack in this image; provide a stub (unused by hypre tests).
if ! ls "${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"/lib/libchaco.* >/dev/null 2>&1; then
  mkdir -p "$SCRATCH/chaco/lib"
  echo 'int interface(void){return 1;}' > "$SCRATCH/chaco/stub.c"
  gcc -shared -fPIC "$SCRATCH/chaco/stub.c" -o "$SCRATCH/chaco/lib/libchaco.so" || fail "chaco stub"
  export CHACO_ROOT="$SCRATCH/chaco"
fi

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

B="$TRUCHAS_BUILD_DIR"
PCG_O=src/truchas/solver/Test/CMakeFiles/test_hypre_pcg_type.dir/test_hypre_pcg_type.F90.o
HYB_O=src/truchas/solver/Test/CMakeFiles/test_hypre_hybrid_type.dir/test_hypre_hybrid_type.F90.o

# The full libtruchas does not build against the installed Petaca (unrelated);
# build everything possible and link the hypre tests against the compiled objects.
/opt/truchas-tools/build-truchas.sh --target src/truchas/libtruchas.so "$PCG_O" "$HYB_O" -- -k 0 > "$SCRATCH/build.log" 2>&1
for o in "$PCG_O" "$HYB_O"; do
  [[ -f $B/$o ]] || { grep -B2 -A10 "Error" "$SCRATCH/build.log" | head -60; fail "could not compile $o"; }
done
for m in fhypre hypre_c_binding pcsr_matrix_type hypre_pcg_type hypre_hybrid_type parallel_communication; do
  [[ -f $B/modules/$m.mod ]] || fail "module $m not built"
done

LIBA="$SCRATCH/libtruchas_objs.a"
( cd "$B" && find src/truchas/CMakeFiles/truchas.dir -name '*.o' -print0 | xargs -0 ar rcs "$LIBA" ) || fail "archive"

LINKLIBS=$(python3 - "$B" "$LIBA" <<'PY'
import sys,re
b,liba=sys.argv[1],sys.argv[2]
txt=open(b+'/build.ninja').read()
m=re.search(r'^build src/truchas/solver/Test/test_hypre_pcg_type:.*?\n((?:  .*\n)+)',txt,re.M)
ll=lp=lf=''
for line in m.group(1).splitlines():
    line=line.strip()
    if line.startswith('LINK_LIBRARIES ='):
        ll=line.split('=',1)[1].replace('src/truchas/libtruchas.so',liba)
    if line.startswith('LINK_PATH ='):
        lp=line.split('=',1)[1]
    if line.startswith('LINK_FLAGS ='):
        lf=line.split('=',1)[1]
print(lf+' '+ll+' '+lp)
PY
)
[[ -n $LINKLIBS ]] || fail "could not determine link line"

link() { # out obj
  ( cd "$B" && gfortran-11 -o "$1" "$2" $LINKLIBS ) > "$SCRATCH/link.log" 2>&1 || { tail -30 "$SCRATCH/link.log"; fail "link of $2 failed"; }
}

run() { # np exe log
  ( cd "$SCRATCH" && timeout 300 mpiexec -n "$1" "$2" ) > "$3" 2>&1
}

# 1. The repository's own hypre solver unit-test programs must run successfully.
link "$SCRATCH/t_pcg" "$PCG_O"
link "$SCRATCH/t_hyb" "$HYB_O"
for np in 1 4; do
  run $np "$SCRATCH/t_pcg" "$SCRATCH/pcg$np.log"; rc=$?
  if [[ $rc -ne 0 ]] || grep -q 'FAIL:' "$SCRATCH/pcg$np.log" || [[ $(grep -c 'PASS:' "$SCRATCH/pcg$np.log") -lt 2 ]]; then
    tail -20 "$SCRATCH/pcg$np.log"; fail "test_hypre_pcg_type ($np ranks) failed rc=$rc"
  fi
  run $np "$SCRATCH/t_hyb" "$SCRATCH/hyb$np.log"; rc=$?
  if [[ $rc -ne 0 ]] || [[ $(grep -c 'hypre: num_itr' "$SCRATCH/hyb$np.log") -lt 4 ]]; then
    tail -20 "$SCRATCH/hyb$np.log"; fail "test_hypre_hybrid_type ($np ranks) failed rc=$rc"
  fi
done
echo "verify: repository hypre unit tests pass"

# 2. Hidden program exercising the fhypre initialize/finalize API directly.
cat > "$SCRATCH/hidden_init.F90" <<'F90'
program hidden_init
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parallel_communication
  use fhypre
  implicit none
  type(hypre_obj) :: A, v
  integer :: ierr, n, ilo, ihi, i, status
  integer, allocatable :: ncols(:), rows(:), cols(:)
  real(r8), allocatable :: vals(:)
  status = 0
  call init_parallel_communication
  call fHYPRE_Initialize
  call fHYPRE_ClearAllErrors
  n = 10
  ilo = (this_pe-1)*n + 1
  ihi = this_pe*n
  A = hypre_null_obj
  v = hypre_null_obj
  call fHYPRE_IJMatrixCreate(ilo, ihi, ilo, ihi, A, ierr)
  if (ierr /= 0) status = 1
  allocate(ncols(n), rows(n), cols(n), vals(n))
  ncols = 1
  rows = [(i, i=ilo,ihi)]
  cols = rows
  vals = 2.0_r8
  call fHYPRE_IJMatrixSetRowSizes(A, ncols, ierr)
  if (ierr /= 0) status = 2
  call fHYPRE_IJMatrixInitialize(A, ierr)
  if (ierr /= 0) status = 3
  call fHYPRE_IJMatrixSetValues(A, n, ncols, rows, cols, vals, ierr)
  if (ierr /= 0) status = 4
  call fHYPRE_IJMatrixAssemble(A, ierr)
  if (ierr /= 0) status = 5
  call fHYPRE_IJVectorCreate(ilo, ihi, v, ierr)
  if (ierr /= 0) status = 6
  call fHYPRE_IJVectorInitialize(v, ierr)
  if (ierr /= 0) status = 7
  call fHYPRE_IJVectorSetValues(v, n, rows, vals, ierr)
  if (ierr /= 0) status = 8
  call fHYPRE_IJVectorAssemble(v, ierr)
  if (ierr /= 0) status = 9
  call fHYPRE_IJVectorDestroy(v, ierr)
  if (ierr /= 0) status = 10
  call fHYPRE_IJMatrixDestroy(A, ierr)
  if (ierr /= 0) status = 11
  call fHYPRE_Finalize
  if (status == 0) then
    if (is_IOP) print '(a)', 'HIDDEN-OK'
  else
    print '(a,i0)', 'HIDDEN-BAD ', status
  end if
  call halt_parallel_communication
  call exit(status)
end program
F90
CMD=$(python3 - "$B" "$SCRATCH/hidden_init.F90" "$SCRATCH/hidden_init.o" <<'PY'
import json,sys,shlex
b,src,obj=sys.argv[1:4]
for e in json.load(open(b+'/compile_commands.json')):
    if e['file'].endswith('test_hypre_pcg_type.F90'):
        a=shlex.split(e['command'])
        out=[];skip=False
        for i,t in enumerate(a):
            if skip: skip=False; continue
            if t=='-c': out+=['-c',src]; skip=True; continue
            if t=='-o': out+=['-o',obj]; skip=True; continue
            if t.startswith('-J'): out.append('-J'+sys.argv[3].rsplit('/',1)[0]); continue
            out.append(t)
        if out and out[0]=='ccache': out=out[1:]
        print(shlex.join(out)); break
PY
)
[[ -n $CMD ]] || fail "no compile command"
( cd "$B" && eval "$CMD" ) > "$SCRATCH/hc.log" 2>&1 || { cat "$SCRATCH/hc.log" | head -30; fail "hidden program does not compile (fHYPRE_Initialize/fHYPRE_Finalize interface?)"; }
link "$SCRATCH/t_hidden" "$SCRATCH/hidden_init.o"
for np in 1 2; do
  run $np "$SCRATCH/t_hidden" "$SCRATCH/hidden$np.log"; rc=$?
  if [[ $rc -ne 0 ]] || ! grep -q HIDDEN-OK "$SCRATCH/hidden$np.log"; then
    tail -20 "$SCRATCH/hidden$np.log"; fail "hidden initialize/finalize program failed ($np ranks) rc=$rc"
  fi
done
echo "verify: hidden fhypre initialize/finalize program passes"

# 3. Main application driver must initialize hypre at startup.
if ! grep -rhEi 'hypre' "$SRC/src/truchas/drivers" "$SRC/src/truchas/communication" 2>/dev/null \
     | sed 's/!.*$//' | grep -Ei 'init' | grep -Eiq '(call|=|\()'; then
  fail "Truchas main driver does not initialize Hypre at startup"
fi

echo PASS
exit 0
