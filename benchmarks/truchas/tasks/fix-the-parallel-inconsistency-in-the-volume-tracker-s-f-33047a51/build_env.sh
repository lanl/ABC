#!/bin/bash
# Installs `truchas-compat-test`, a helper that builds and tests a scratch copy of the
# Truchas tree after applying container-compatibility fixes (this 2019-era tree does not
# configure/build/run against the image's gfortran-11 / HDF5 1.14 / petaca / hypre stack
# as-is). The solver's own tree is never modified by the helper.
set -euo pipefail

DEST=/usr/local/bin
[[ -w "$DEST" ]] || DEST=/opt/truchas-tools
[[ -w "$DEST" ]] || { mkdir -p "$HOME/bin"; DEST="$HOME/bin"; }
HELPER="$DEST/truchas-compat-test"

cat > "$HELPER" <<'HELPER_EOF'
#!/bin/bash
# usage: truchas-compat-test [--src DIR] [--no-test] [ctest args...]
set -euo pipefail
SRC=""
RUN_TEST=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --src) SRC="$2"; shift 2 ;;
    --no-test) RUN_TEST=0; shift ;;
    *) break ;;
  esac
done
if [[ -z "$SRC" ]]; then
  for c in "${TRUCHAS_SOURCE_DIR:-}" /workspace/truchas /workspace "$PWD"; do
    [[ -n "$c" && -f "$c/CMakeLists.txt" && -d "$c/src/truchas" ]] && { SRC="$c"; break; }
  done
fi
[[ -n "$SRC" ]] || { echo "cannot find Truchas source tree; use --src DIR" >&2; exit 2; }
SRC="$(cd "$SRC" && pwd)"

ROOT="${TRUCHAS_COMPAT_DIR:-/tmp/truchas-compat}"
COPY="$ROOT/src"
SHIM="$ROOT/shim"
mkdir -p "$COPY" "$SHIM/bin" "$SHIM/lib" "$SHIM/py/scipy"
rsync -a --delete --exclude=.git --exclude='/build*' "$SRC/" "$COPY/"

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
python3 "$SHIM/compat.py" "$COPY" "$SHIM" >/dev/null

export PYTHONPATH="$SHIM/py${PYTHONPATH:+:$PYTHONPATH}"
export TRUCHAS_SOURCE_DIR="$COPY"
export TRUCHAS_BUILD_DIR="$ROOT/build"
export TRUCHAS_INSTALL_DIR="$ROOT/install"

if [[ ! -f "$TRUCHAS_BUILD_DIR/CMakeCache.txt" ]]; then
  /opt/truchas-tools/configure-truchas.sh Release > "$ROOT/configure.log" 2>&1 || { tail -40 "$ROOT/configure.log"; echo "configure failed (log: $ROOT/configure.log)" >&2; exit 1; }
  /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$ROOT/build.log" 2>&1 || true
fi
if ! /opt/truchas-tools/build-truchas.sh > "$ROOT/build.log" 2>&1; then
  if ! /opt/truchas-tools/build-truchas.sh > "$ROOT/build.log" 2>&1; then
    grep -A15 '^FAILED' "$ROOT/build.log" | head -80
    echo "build failed (log: $ROOT/build.log)" >&2; exit 1
  fi
fi
echo "build OK: $TRUCHAS_BUILD_DIR"
[[ $RUN_TEST == 1 ]] || exit 0
exec /opt/truchas-tools/test-truchas.sh "$@"
HELPER_EOF
chmod +x "$HELPER"
echo "installed $HELPER"
