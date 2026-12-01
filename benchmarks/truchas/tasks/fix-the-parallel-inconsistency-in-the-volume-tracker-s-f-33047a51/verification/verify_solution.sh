#!/bin/bash
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

# --- Guard: the covering tests and their reference data must be untouched ---
check_sum() {
  local f="$SRC/$1" want="$2"
  [[ -f "$f" ]] || fail "missing required file: $1"
  local got; got="$(sha256sum "$f" | awk '{print $1}')"
  [[ "$got" == "$want" ]] || fail "required test/reference file was modified: $1"
}
check_sum test/htvoid1/test.py d4d813cc6e51a7aee570e484d92ba887bb343f78e73fceb473f8cc14edea6294
check_sum test/htvoid1/htvoid1.inp 1017b4ff94b8937366ad1692ac7e8cffa60de751a3ffd74a44f4e0188801fb10
check_sum test/htvoid1/channel-3.gen 97bf4caac59b2edb661cb3ba9c1acfa9474f898dd4e5f1f1c701979d83f977d1
check_sum test/htvoid1/htvoid1_pgolden/htvoid1.h5 43036dc48ada980b16658c223c655790fcc23e12606e16d81f9b93de648a0f0b
check_sum test/free-surf-flow/test4.py eb5bc496f53286c6c45cce92021014babef5aa35f648e95c6f2b793f0b7bd9d1
check_sum test/free-surf-flow/free-surf-flow-4.inp 79cf1f543f8df44aab37b2a5224888f35911652a16105dcce28896312b004531
check_sum test/free-surf-flow/free-surf-flow-4_golden/free-surf-flow-4.h5 1272783986cfc5d9c2011f50e6c0fcec734d635911ae61383a2b580b22bbac0a
check_sum src/python/truchas/TruchasData.py 5e09f9252cdcd31dfee220aa18a99acdabb9cf5641db4cc829c41194b08fe4b7
check_sum src/python/truchas/TruchasEnvironment.py 5af784a881923f8e3e8e0a2ce7b72dfe4743bd20ff47e964911506b9550c758c
check_sum src/python/truchas/TruchasTest.py 306a23461d6ab3bf8490690e6bd11069c82a5936d301049117b9a6a514c20f4d

# --- Copy the tree and apply the container-compatibility layer to the copy ---
COPY="$SCRATCH/src"
SHIM="$SCRATCH/shim"
mkdir -p "$COPY" "$SHIM/bin" "$SHIM/lib" "$SHIM/py/scipy"
rsync -a --exclude=.git --exclude='/build*' "$SRC/" "$COPY/"

cat > "$SHIM/py/scipy/__init__.py" <<'PY'
from numpy import *
from numpy import __version__
from . import linalg
PY
cat > "$SHIM/py/scipy/linalg.py" <<'PY'
from numpy.linalg import *
PY
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$SHIM/lib/libhdf5.so"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$SHIM/lib/libhdf5_hl.so"
cat > "$SHIM/bin/h5pcc" <<SH
#!/bin/sh
if [ "\$1" = "-show" ]; then shift; echo mpicc -I/opt/truchas-tpl/include "\$@" -L$SHIM/lib -lhdf5_hl -lhdf5 -Wl,-rpath,/opt/truchas-tpl/lib; exit 0; fi
if [ "\$1" = "-showconfig" ]; then cat /opt/truchas-tpl/lib/libhdf5.settings; exit 0; fi
exec mpicc -I/opt/truchas-tpl/include "\$@" -L$SHIM/lib -lhdf5_hl -lhdf5 -Wl,-rpath,/opt/truchas-tpl/lib
SH
chmod +x "$SHIM/bin/h5pcc"

cat > "$SHIM/compat.py" <<'PYEOF'
import os, re, sys

root = sys.argv[1]
shim = sys.argv[2]

def edit(rel, pairs, regex=False):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        print("compat: missing file", rel)
        return
    s = open(p).read()
    o = s
    for a, b in pairs:
        if b in s:
            continue
        if a in s:
            s = s.replace(a, b)
        else:
            print("compat: pattern not found in", rel, ":", a.splitlines()[0][:60])
    if s != o:
        open(p, "w").write(s)

cfg = os.path.join(root, "config", "linux-gcc.cmake")
open(cfg, "w").write("""set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_C_COMPILER gcc CACHE STRING "C Compiler")
set(CMAKE_Fortran_COMPILER gfortran CACHE STRING "Fortran Compiler")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "Fortran compile flags")
set(HDF5_C_COMPILER_EXECUTABLE %s/bin/h5pcc CACHE FILEPATH "")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE TRUE CACHE BOOL "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
""" % shim)

edit("cmake/Modules/FindExodus.cmake", [
    ('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')])

edit("CMakeLists.txt", [
    ("if(ENABLE_DYNAMIC_LOADING)\n  list(APPEND Truchas_PREPROCESSOR -DENABLE_DYNAMIC_LOADING)",
     "if(CMAKE_Fortran_COMPILER_ID MATCHES GNU)\n  list(APPEND Truchas_PREPROCESSOR -DNO_2008_LHS_POLY_REALLOC)\n  add_definitions(-DNO_2008_LHS_POLY_REALLOC)\nendif()\n\nif(ENABLE_DYNAMIC_LOADING)\n  list(APPEND Truchas_PREPROCESSOR -DENABLE_DYNAMIC_LOADING)")])

edit("src/truchas/flow/algebraic_turb_model_type.F90", [
    ("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)"),
    ("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)")])

edit("src/truchas/distributed_mesh/mesh_manager.F90", [
    ("call plist%set ('mesh', any_mesh(smesh))", "am%mesh => smesh; call plist%set ('mesh', am)"),
    ("call plist%set ('mesh', any_mesh(umesh))", "am%mesh => umesh; call plist%set ('mesh', am)")])
p = os.path.join(root, "src/truchas/distributed_mesh/mesh_manager.F90")
s = open(p).read()
if "type(any_mesh) :: am" not in s:
    s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: am\n", 1)
    open(p, "w").write(s)

edit("src/truchas/materials/matl_mesh_func_type.F90", [
    ("    call first%mset%add(matids)\n",
     "    block; integer :: kk; do kk = 1, size(matids); call first%mset%add(matids(kk)); end do; end block\n"),
    ("      call set%add(this%reg(n)%mlist)\n",
     "      block; integer :: kk; do kk = 1, size(this%reg(n)%mlist); call set%add(this%reg(n)%mlist(kk)); end do; end block\n")])

for rel in ["src/truchas/flow/turbulence_models.F90", "src/truchas/flow/flow_bc_factory_type.F90"]:
    p = os.path.join(root, rel)
    if os.path.exists(p):
        s = open(p).read()
        n = re.sub(r"^( *)call (\w+%get\([^\n]*?), stat=stat\)$",
                   r"\1block; character(:), allocatable :: pl_em; call \2, stat=stat, errmsg=pl_em); end block",
                   s, flags=re.M)
        if n != s:
            open(p, "w").write(n)

edit("src/truchas/solver/hypre_ext.c", [
    ("  int ierr;\n  ierr = HYPRE_IJMatrixCreate(", "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate("),
    ("  int ierr;\n  ierr = HYPRE_IJVectorCreate(", "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(")])

edit("src/packages/scorpio/scorpio.h", [
    ("\tint scorpio_create_dataset_group( char *group_name,", "\thid_t scorpio_create_dataset_group( char *group_name,"),
    ("int scorpio_close_dataset_group( int groupid,", "int scorpio_close_dataset_group( hid_t groupid,"),
    ("int scorpio_create_link(char *target, int link_loc_id,", "int scorpio_create_link(char *target, hid_t link_loc_id,")])
edit("src/packages/scorpio/scorpio_write.c", [
    ("int scorpio_close_dataset_group( int groupid,", "int scorpio_close_dataset_group( hid_t groupid,"),
    ("\nint scorpio_create_dataset_group( char *group_name,", "\nhid_t scorpio_create_dataset_group( char *group_name,"),
    ("int scorpio_create_link(char *target, int link_loc_id,", "int scorpio_create_link(char *target, hid_t link_loc_id,")])
edit("src/packages/scorpio/scorpioftn.c", [
    ("*ierr = scorpio_close_dataset_group(*groupid,", "*ierr = scorpio_close_dataset_group((hid_t)*groupid,"),
    ("*mygroupid = scorpio_create_dataset_group(", "*mygroupid = (int)scorpio_create_dataset_group(")])

edit("src/truchas/truchasio/scorpio_c_binding.F90", [
    ("use,intrinsic :: iso_c_binding, only: c_ptr, c_char, c_double, c_int, c_int8_t\n",
     "use,intrinsic :: iso_c_binding, only: c_ptr, c_char, c_double, c_int, c_int8_t, c_int64_t\n"),
    ("""      import c_int, c_char, c_ptr
      character(kind=c_char), intent(in) :: group_name(*)
      integer(c_int), value :: fhandle
      type(c_ptr), value :: myIOgroup
      integer(c_int) :: groupid""", """      import c_int, c_char, c_ptr, c_int64_t
      character(kind=c_char), intent(in) :: group_name(*)
      integer(c_int), value :: fhandle
      type(c_ptr), value :: myIOgroup
      integer(c_int64_t) :: groupid"""),
    ("""      import c_int, c_ptr
      integer(c_int), value :: groupid, fhandle""", """      import c_int, c_ptr, c_int64_t
      integer(c_int64_t), value :: groupid
      integer(c_int), value :: fhandle"""),
    ("""      import c_int, c_char, c_ptr
      character(kind=c_char) :: target(*), link_name(*)
      integer(c_int), value :: link_loc_id, fhandle""", """      import c_int, c_char, c_ptr, c_int64_t
      character(kind=c_char) :: target(*), link_name(*)
      integer(c_int64_t), value :: link_loc_id
      integer(c_int), value :: fhandle"""),
    ("""      import c_ptr, c_char, c_int, c_double
      character(kind=c_char), intent(in) :: name(*)
      integer(c_int), value :: sid""", """      import c_ptr, c_char, c_int, c_double, c_int64_t
      character(kind=c_char), intent(in) :: name(*)
      integer(c_int64_t), value :: sid"""),
    ("""      type(c_ptr), value :: myIOgroup
      integer(c_int) :: pid
    end function""", """      type(c_ptr), value :: myIOgroup
      integer(c_int64_t) :: pid
    end function"""),
    ("""      import c_ptr, c_int, c_double
      integer(c_int), value :: pid""", """      import c_ptr, c_int, c_double, c_int64_t
      integer(c_int64_t), value :: pid""")])

edit("src/truchas/truchasio/scorpio_file_type.F90", [
    ("use,intrinsic :: iso_fortran_env, only: int8, int32, real64\n", "use,intrinsic :: iso_fortran_env, only: int8, int32, int64, real64\n"),
    ("  integer function create_group(this, name) result(groupid)", "  integer(int64) function create_group(this, name) result(groupid)"),
    ("    integer, intent(in) :: groupid\n    call scorpio_close_dataset_group", "    integer(int64), intent(in) :: groupid\n    call scorpio_close_dataset_group"),
    ("    integer, intent(in) :: link_loc_id\n", "    integer(int64), intent(in) :: link_loc_id\n"),
    ("  integer function create_probe_real64_r2(this, sid, name, data) result(pid)", "  integer(int64) function create_probe_real64_r2(this, sid, name, data) result(pid)"),
    ("    integer, intent(in) :: sid\n    character(*), intent(in) :: name\n    real(real64), intent(in) :: data(:,:)",
     "    integer(int64), intent(in) :: sid\n    character(*), intent(in) :: name\n    real(real64), intent(in) :: data(:,:)"),
    ("    integer, intent(in) :: pid\n    real(real64), intent(in), contiguous :: data(:,:)",
     "    integer(int64), intent(in) :: pid\n    real(real64), intent(in), contiguous :: data(:,:)")])

p = os.path.join(root, "src/truchas/truchasio/truchas_h5_outfile.F90")
if os.path.exists(p):
    s = open(p).read()
    s = s.replace("use,intrinsic :: iso_fortran_env, only: int8, int32, real64\n", "use,intrinsic :: iso_fortran_env, only: int8, int32, int64, real64\n")
    s = s.replace("    integer :: groupid = -1 ! simulation group hdf5 id", "    integer(int64) :: groupid = -1 ! simulation group hdf5 id")
    s = s.replace("    integer :: datasetid  ! HDF5 dataset ID", "    integer(int64) :: datasetid  ! HDF5 dataset ID")
    s = re.sub(r"^    integer :: gid$", "    integer(int64) :: gid", s, flags=re.M)
    open(p, "w").write(s)
print("compat: done")
PYEOF
python3 "$SHIM/compat.py" "$COPY" "$SHIM"

export PYTHONPATH="$SHIM/py${PYTHONPATH:+:$PYTHONPATH}"
export TRUCHAS_SOURCE_DIR="$COPY"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

echo "=== configure ==="
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "=== build ==="
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build0.log" 2>&1 || true
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || /opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { grep -A15 '^FAILED' "$SCRATCH/build.log" | head -80; fail "build failed"; }

# --- Requirement: both tests registered and not labelled NOT_WORKING ---
listed() { /opt/truchas-tools/test-truchas.sh -N "$@" 2>/dev/null | grep -Ec '^\s*Test +#' || true; }
n_all="$(listed -R '^(htvoid1|free-surf-flow-4)$')"
n_nw="$(listed -R '^(htvoid1|free-surf-flow-4)$' -L NOT_WORKING)"
echo "registered: $n_all, labelled NOT_WORKING: $n_nw"
[[ "$n_all" == 2 ]] || fail "htvoid1 and free-surf-flow-4 must both be registered ctest tests"
[[ "$n_nw" == 0 ]] || fail "htvoid1 / free-surf-flow-4 must not carry the NOT_WORKING label"

# --- Primary check: the two 4-rank regression tests ---
echo "=== target tests ==="
if ! TEST_JOBS=2 /opt/truchas-tools/test-truchas.sh -R '^(htvoid1|free-surf-flow-4)$' > "$SCRATCH/target.log" 2>&1; then
  grep -E 'Test +#|FAIL:|PASS:' "$SCRATCH/target.log" || true
  fail "htvoid1 / free-surf-flow-4 failed"
fi
grep -E 'Test +#' "$SCRATCH/target.log"
grep -q '100% tests passed, 0 tests failed out of 2$' "$SCRATCH/target.log" || fail "unexpected target test count"

# --- Regression guard: FLOW and DIFFUSION suites (minus tests that fail in this container regardless) ---
echo "=== regression guard ==="
EXCL='^(htvoid1|free-surf-flow-4|free-surf-flow-old-5|diverging-duct-old-0|diverging-duct-0)$'
if ! /opt/truchas-tools/test-truchas.sh -L 'FLOW|DIFFUSION' -LE NOT_WORKING -E "$EXCL" > "$SCRATCH/guard.log" 2>&1; then
  grep -E '\*\*\*|tests passed' "$SCRATCH/guard.log" || true
  fail "regressions in FLOW/DIFFUSION test suites"
fi
grep -E 'tests passed' "$SCRATCH/guard.log"
n_guard="$(grep -Eo 'out of [0-9]+' "$SCRATCH/guard.log" | tail -1 | awk '{print $3}')"
[[ "${n_guard:-0}" -ge 150 ]] || fail "regression guard ran too few tests ($n_guard)"

echo PASS
