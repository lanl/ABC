#!/bin/bash
# Hidden verifier: parallel initialization consolidated into
# parallel_communication::init_parallel_communication(argv); legacy
# parallel_util_module / parallel_info_module removed.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
# Accept either the repo root or a parent dir containing truchas/
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "not a Truchas tree: $SRC"

# ---------------------------------------------------------------------------
# 1. Structural: the legacy modules must be gone (no definition, no use).
# ---------------------------------------------------------------------------
STRUCT_HITS="$(cd "$SRC" && find src test -type f \( -iname '*.f90' -o -iname '*.f' -o -iname '*.fpp' -o -iname '*.inc' \) -print0 2>/dev/null \
  | xargs -0 -r awk '
      { line=$0; sub(/!.*/, "", line); l=tolower(line) }
      l ~ /^[ \t]*module[ \t]+parallel_(util|info)_module([ \t]|$)/ { print FILENAME": "$0 }
      l ~ /^[ \t]*use[ \t,:]*([a-z_ ,]*::)?[ \t]*parallel_(util|info)_module([ \t,]|$)/ { print FILENAME": "$0 }
    ')"
if [[ -n "$STRUCT_HITS" ]]; then
  echo "$STRUCT_HITS"
  fail "legacy parallel_util_module/parallel_info_module still defined or used"
fi
CM_HITS="$(cd "$SRC" && find src -name CMakeLists.txt -print0 | xargs -0 -r grep -niE '^[^#]*parallel_(util|info)_module' || true)"
if [[ -n "$CM_HITS" ]]; then
  echo "$CM_HITS"
  fail "CMake still registers legacy parallel modules"
fi

# ---------------------------------------------------------------------------
# 2. Build the full tree (library, executable, unit tests) in scratch.
#    The container's prebuilt TPLs are newer than this snapshot, so apply
#    environment-compatibility shims to a scratch copy (unrelated to the task).
# ---------------------------------------------------------------------------
WORK="$SCRATCH/src"
BUILD="$SCRATCH/build"
STUB="$SCRATCH/stub"
mkdir -p "$WORK" "$BUILD" "$STUB"
cp -a "$SRC/." "$WORK/" || fail "copy failed"
rm -rf "$WORK/.git"

# Petaca API drift: parameter_list%name()/set_name() -> path()/set_path(),
# and real defaults must be passed by keyword.
grep -rlZ --include='*.F90' -E '(params|plist)%name\(\)' "$WORK/src" 2>/dev/null \
  | xargs -0 -r sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g'
grep -rlZ --include='*.F90' 'params%set_name(' "$WORK/src" 2>/dev/null \
  | xargs -0 -r sed -i 's/params%set_name(/params%set_path(/g'
ATM="$WORK/src/truchas/flow/algebraic_turb_model_type.F90"
[[ -f "$ATM" ]] && sed -i -E "s/(call params%get\('[^']*', *this%[a-z_]+), *([0-9.e_r8-]+)\)/\1, default=\2)/" "$ATM"

# Chaco is not in the TPL stack; provide a stub library (not exercised here).
printf 'int interface(void){return 1;}\n' > "$STUB/chaco.c"
gcc-11 -shared -fPIC "$STUB/chaco.c" -o "$STUB/libchaco.so" || fail "chaco stub build failed"

# HDF5 discovery hint for the TPL's renamed libraries.
cat > "$BUILD/CMakeCache.txt" <<EOF
HDF5_hdf5_LIBRARY_RELEASE:FILEPATH=/opt/truchas-tpl/lib/libtruchas-hdf5.so
HDF5_hdf5_hl_LIBRARY_RELEASE:FILEPATH=/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so
EOF

export TRUCHAS_SOURCE_DIR="$WORK"
export TRUCHAS_BUILD_DIR="$BUILD"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export CHACO_ROOT="$STUB"

echo "verify: configuring"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

echo "verify: building"
if ! /opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1; then
  grep -E -A12 '^FAILED' "$SCRATCH/build.log" | head -80
  fail "build failed"
fi

# ---------------------------------------------------------------------------
# 3. Existing unit test that exercises parallel startup.
# ---------------------------------------------------------------------------
LIST="$(/opt/truchas-tools/test-truchas.sh -N -R '^test_flow_operators-1p$' 2>&1)"
echo "$LIST" | grep -q 'Total Tests: 1' || { echo "$LIST"; fail "test_flow_operators-1p not registered"; }
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R '^test_flow_operators-1p$' > "$SCRATCH/t1.log" 2>&1 \
  || { tail -40 "$SCRATCH/t1.log"; fail "test_flow_operators-1p failed"; }

# ---------------------------------------------------------------------------
# 4. Behavioural probe: single-call initialization via
#    init_parallel_communication(argv) must initialize PGSLib and set the
#    module's parallel configuration variables, serially and in parallel.
# ---------------------------------------------------------------------------
PROBE="$SCRATCH/probe"
mkdir -p "$PROBE"
cat > "$PROBE/probe.F90" <<'EOF'
program probe
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH
  use parallel_communication
  implicit none
  character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  integer :: n, s, d, i
  logical :: ok
  integer, allocatable :: loc(:), col(:)
  call init_parallel_communication(argv)
  ok = .true.
  n = global_sum(1)
  s = global_sum(this_PE)
  d = global_sum(delta_IOP)
  ok = ok .and. (nPE == n) .and. (nPE >= 1)
  ok = ok .and. (this_PE >= 1 .and. this_PE <= nPE)
  ok = ok .and. (s == nPE*(nPE+1)/2)
  ok = ok .and. (IO_PE == 1) .and. (global_maxval(IO_PE) == global_minval(IO_PE))
  ok = ok .and. (is_IOP .eqv. (this_PE == IO_PE))
  ok = ok .and. (delta_IOP == merge(1,0,is_IOP)) .and. (d == 1)
  allocate(loc(2)); loc = this_PE
  allocate(col(merge(2*nPE,0,is_IOP)))
  call collate(col, loc)
  if (is_IOP) then
    if (size(col) == 2*nPE) then
      ok = ok .and. all([( col(i) == (i+1)/2, i=1,2*nPE )])
    else
      ok = .false.
    end if
  end if
  ok = global_all(ok)
  print '(a,i0,a,i0,a,i0,a,l1,a,i0,a,l1)', 'rank ', this_PE, ' nPE ', nPE, &
      ' IO_PE ', IO_PE, ' is_IOP ', is_IOP, ' delta ', delta_IOP, ' ok ', ok
  if (is_IOP .and. ok) print '(a)', 'PROBE_OK'
  call halt_parallel_communication()
end program
EOF
PGSINC="$BUILD/src/packages/pgslib/include"
PGSFE="$BUILD/src/packages/pgslib/src/interface"
PGSPAR="$BUILD/src/packages/pgslib/src/par-src"
LIBT="$BUILD/src/truchas"
( cd "$PROBE" && OMPI_FC=gfortran-11 mpifort -ffree-line-length-none \
    -I"$BUILD/modules" -I"$PGSINC" probe.F90 -o probe \
    -L"$LIBT" -ltruchas -L"$PGSFE" -lpgslib_fe \
    -Wl,-rpath,"$LIBT:$PGSFE:$PGSPAR:/opt/truchas-tpl/lib:$STUB" ) > "$PROBE/compile.log" 2>&1 \
  || { cat "$PROBE/compile.log"; fail "probe using init_parallel_communication(argv) did not compile"; }

for np in 1 3; do
  OUT="$(cd "$PROBE" && timeout 120 mpiexec -n $np ./probe 2>&1)"
  rc=$?
  echo "$OUT"
  [[ $rc -eq 0 ]] || fail "probe on $np ranks exited with $rc"
  [[ "$(echo "$OUT" | grep -c '^PROBE_OK$')" -eq 1 ]] || fail "probe on $np ranks: parallel state incorrect"
done

echo PASS
exit 0
