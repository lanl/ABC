#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 OMPI_MCA_rmaps_base_oversubscribe=1
export OMPI_FC=gfortran-11

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Stub Chaco library (not part of the TPL stack in this image; not needed here).
mkdir -p "$SCRATCH/chaco/lib"
echo 'void abcrunner_chaco_stub(void){}' > "$SCRATCH/chaco/stub.c"
gcc -c "$SCRATCH/chaco/stub.c" -o "$SCRATCH/chaco/stub.o" && ar rcs "$SCRATCH/chaco/lib/libchaco.a" "$SCRATCH/chaco/stub.o" || fail "chaco stub"

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export CHACO_ROOT="${CHACO_ROOT:-$SCRATCH/chaco}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
grep -q '^ENABLE_DYNAMIC_LOADING:BOOL=ON' "$TRUCHAS_BUILD_DIR/CMakeCache.txt" || fail "dynamic loading not enabled"

# Some unrelated modules do not compile against the image's Petaca; keep going
# and use whatever objects were produced.
/opt/truchas-tools/build-truchas.sh -- -k 0 > "$SCRATCH/build.log" 2>&1 || true

B="$TRUCHAS_BUILD_DIR"
OBJDIR="$B/src/truchas/CMakeFiles/truchas.dir"
for o in functions/vfunction_namelist.F90.o functions/vector_func_factories.F90.o functions/vector_func_table.F90.o; do
  [[ -f "$OBJDIR/$o" ]] || { grep -B2 -A12 'FAILED: .*functions/' "$SCRATCH/build.log" | head -80; fail "missing object $o"; }
done

find "$OBJDIR" -name '*.o' > "$SCRATCH/objs.txt"
ar rcs "$SCRATCH/libt.a" $(cat "$SCRATCH/objs.txt") || fail "archive"

LINKLIBS=$(grep -m1 -A40 '^build src/truchas/libtruchas.so:' "$B/build.ninja" | grep -m1 '^  LINK_LIBRARIES = ' | sed 's/^  LINK_LIBRARIES = //')
[[ -n "$LINKLIBS" ]] || fail "could not determine link libraries"

D="$SCRATCH/drv"; mkdir -p "$D"
cat > "$D/drv.F90" <<'EOF'
program drv
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parallel_communication, only: init_parallel_communication, halt_parallel_communication, this_pe
  use truchas_env, only: prefix, overwrite_output
  use truchas_logging_services
  use vfunction_namelist, only: read_vfunction_namelists
  use vector_func_class
  use vector_func_table, only: lookup_func
  implicit none
  class(vector_func), allocatable :: f
  integer :: lun, i, j, ou
  character(32) :: names(3), fname
  real(r8) :: x(4)
  call init_parallel_communication
  prefix = 'drv'
  overwrite_output = .true.
  call TLS_initialize
  open(newunit=lun, file='test.inp', action='read', status='old')
  call read_vfunction_namelists(lun)
  close(lun)
  write(fname,'(a,i0,a)') 'result.', this_pe, '.txt'
  open(newunit=ou, file=trim(fname), action='write', status='replace')
  names = [character(32) :: 'vfa', 'vfb', 'vft']
  x = [0.5_r8, 1.0_r8, 2.0_r8, 3.0_r8]
  do j = 1, size(names)
    call lookup_func(trim(names(j)), f)
    if (.not.allocated(f)) then
      write(ou,'(a,1x,a)') trim(names(j)), 'MISSING'
      cycle
    end if
    write(ou,'(a,1x,a,1x,i0)') trim(names(j)), 'DIM', f%dim
    write(ou,'(a,1x,a,*(1x,es24.16))') trim(names(j)), 'EVAL', f%eval(x)
    write(ou,'(a,1x,a,*(1x,es24.16))') trim(names(j)), 'COMP', (f%eval_comp(i, x), i=1,f%dim)
    deallocate(f)
  end do
  close(ou)
  call halt_parallel_communication
end program
EOF
( cd "$D" && mpifort -I"$B/modules" -I/opt/truchas-tpl/include -I/opt/truchas-tpl/lib drv.F90 -o drv "$SCRATCH/libt.a" $LINKLIBS ) > "$SCRATCH/link.log" 2>&1 || { tail -30 "$SCRATCH/link.log"; fail "driver link failed"; }

cat > "$D/uvf.c" <<'EOF'
void uvf_three(const double v[], const double p[], double r[]) {
  r[0] = p[0]*v[0] + v[1];
  r[1] = p[1]*v[2] - v[3]*v[0];
  r[2] = p[2] + v[1]*v[2]*v[3];
}
void uvf_two(const double v[], const double p[], double r[]) {
  (void)p;
  r[0] = v[0] + v[1] + v[2] + v[3];
  r[1] = 7.25*v[0] - v[3];
}
EOF
gcc -shared -fPIC -o "$D/libuvf.so" "$D/uvf.c" || fail "user library build"

run_case() {  # $1=case dir $2=np
  local c="$1" np="$2"
  ( cd "$c" && env -u LD_LIBRARY_PATH timeout 120 mpirun -np "$np" "$D/drv" ) > "$c/run.log" 2>&1
}

check_case() { # $1=case dir $2=np
  python3 - "$1" "$2" <<'PY'
import sys, os
c, np_ = sys.argv[1], int(sys.argv[2])
x = [0.5, 1.0, 2.0, 3.0]
p = [2.0, -3.0, 10.0]
exp = {
 'vfa': [p[0]*x[0]+x[1], p[1]*x[2]-x[3]*x[0], p[2]+x[1]*x[2]*x[3]],
 'vfb': [x[0]+x[1]+x[2]+x[3], 7.25*x[0]-x[3]],
}
# tabular reference: t=0.5 between (0: 1,2,3) and (1: 3,6,9) -> (2,4,6)
exp['vft'] = [2.0, 4.0, 6.0]
ok = True
for rank in range(1, np_+1):
    fn = os.path.join(c, 'result.%d.txt' % rank)
    if not os.path.exists(fn):
        print('missing', fn); ok = False; continue
    got = {}
    for line in open(fn):
        t = line.split()
        if len(t) >= 2:
            got.setdefault(t[0], {})[t[1]] = t[2:]
    for k, v in exp.items():
        g = got.get(k)
        if g is None or 'DIM' not in g:
            print('rank', rank, k, 'not found'); ok = False; continue
        if int(g['DIM'][0]) != len(v):
            print('rank', rank, k, 'dim', g['DIM']); ok = False; continue
        for key in ('EVAL', 'COMP'):
            vals = [float(s) for s in g[key]]
            if len(vals) != len(v) or any(abs(a-b) > 1e-12*max(1.0, abs(b)) for a, b in zip(vals, v)):
                print('rank', rank, k, key, vals, 'expected', v); ok = False
sys.exit(0 if ok else 1)
PY
}

# Case 1: absolute path, with parameters / without parameters, plus tabular; serial and 2 ranks.
C1="$D/case1"; mkdir -p "$C1"
cat > "$C1/test.inp" <<EOF
&VFUNCTION
  name = 'vfa'
  type = 'library'
  library_path = '$D/libuvf.so'
  library_symbol = 'uvf_three'
  dim = 3
  parameters = 2.0, -3.0, 10.0
/
&VFUNCTION
  name = 'vft'
  type = 'tabular'
  tabular_data(:,1) = 0.0, 1.0, 2.0, 3.0
  tabular_data(:,2) = 1.0, 3.0, 6.0, 9.0
  tabular_dim = 1
/
&VFUNCTION
  name = 'vfb'
  type = 'library'
  library_path = '$D/libuvf.so'
  library_symbol = 'uvf_two'
  dim = 2
/
EOF
for np in 1 2; do
  rm -f "$C1"/result.*.txt
  run_case "$C1" $np || { tail -20 "$C1/run.log"; fail "case1 np=$np run failed"; }
  check_case "$C1" $np || { tail -20 "$C1/run.log"; fail "case1 np=$np wrong results"; }
done
echo "verify: case1 ok"

# Case 2: bare library file name resolved relative to the working directory.
C2="$D/case2"; mkdir -p "$C2"; cp "$D/libuvf.so" "$C2/libuvf_local.so"
sed -e "s|$D/libuvf.so|libuvf_local.so|" "$C1/test.inp" > "$C2/test.inp"
run_case "$C2" 1 || { tail -20 "$C2/run.log"; fail "case2 run failed"; }
check_case "$C2" 1 || { tail -20 "$C2/run.log"; fail "case2 wrong results"; }
echo "verify: case2 ok"

# Case 3: missing symbol must terminate with an error.
C3="$D/case3"; mkdir -p "$C3"
sed -e "s|'uvf_two'|'no_such_symbol_xyz'|" "$C1/test.inp" > "$C3/test.inp"
if run_case "$C3" 1 && [[ -f "$C3/result.1.txt" ]]; then
  fail "case3: missing symbol did not cause an error"
fi
echo "verify: case3 ok"

echo PASS
