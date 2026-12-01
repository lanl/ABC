#!/bin/bash
# Environment setup for the Truchas pressure-pin task.
# The 2018-era Truchas tree does not configure/build against the container's
# modern TPL stack unmodified.  This installs a small helper kit (outside the
# workspace) that copies a tree to scratch, applies build-compatibility
# patches there (never touching the original tree), builds it, and runs decks.
set -euo pipefail
KIT=/opt/truchas-compat
mkdir -p "$KIT"
cat > "$KIT/compat.py" <<'PYEOF'
import os, re, sys
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)
def top(s):
    if 'CMAKE_POLICY_VERSION_MINIMUM' not in s:
        s = s.replace('cmake_minimum_required(VERSION 3.5)', 'cmake_minimum_required(VERSION 3.5)\nset(CMAKE_POLICY_VERSION_MINIMUM 3.5)', 1)
    s = re.sub(r'find_package\(PythonInterp REQUIRED\)', '', s)
    s = re.sub(r'find_package\(PythonLibs REQUIRED\)', '', s)
    s = re.sub(r'find_package\(NumPy\)', '', s)
    s = re.sub(r'find_package\(SWIG\)', '', s)
    s = re.sub(r'if\(NOT SWIG_FOUND\)\s*\n\s*message\(FATAL_ERROR[^\n]*\n\s*endif\(\)', '', s)
    s = s.replace('find_package(HDF5 "1.8.8" COMPONENTS C HL)',
        'set(HDF5_FOUND True)\nset(HDF5_IS_PARALLEL True)\nset(HDF5_HL_FOUND True)\n'
        'set(HDF5_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include ${MPI_C_INCLUDE_DIRS})\n'
        'set(HDF5_C_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so)\n'
        'set(HDF5_HL_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so)\n'
        'set(HDF5_LIBRARIES ${HDF5_C_LIBRARIES} ${HDF5_HL_LIBRARIES})')
    s = re.sub(r'^add_subdirectory\(test\)\s*$', '', s, flags=re.M)
    return s
edit('CMakeLists.txt', top)
edit('cmake/Modules/FindExodus.cmake', lambda s: s.replace('find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)').replace('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)'))
os.makedirs(os.path.join(root, 'config'), exist_ok=True)
open(os.path.join(root, 'config/linux-gcc.cmake'), 'w').write(
    'set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -std=legacy -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "Fortran compile flags")\n'
    'set(CMAKE_C_FLAGS "-fcommon -DH5_USE_110_API" CACHE STRING "C flags")\n')
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\(python\)\s*$', '', s, flags=re.M))
edit('src/tools/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\(post_processors\)', '#add_subdirectory(post_processors)', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))
edit('src/packages/danu/src/danu_dataset.h', lambda s: re.sub(r'^herr_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(', r'hid_t \1(', s, flags=re.M))
edit('src/packages/danu/src/danu_link.h', lambda s: re.sub(r'^herr_t (danu_link_create_\w+)\(', r'hid_t \1(', s, flags=re.M))
edit('src/packages/danu/src/danu_mesh.h', lambda s: re.sub(r'^herr_t (mesh_create_coordinates)\(', r'hid_t \1(', s, flags=re.M))
edit('src/packages/danu/src/mesh.c', lambda s: s.replace('herr_t mesh_create_connectivity(hid_t mid, int nelem)', 'hid_t mesh_create_connectivity(hid_t mid, int nelem)'))
def ubik(s):
    if 'target_link_libraries(ubiksolve pgslib_fe)' not in s:
        s = s.replace('add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)', 'add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)\ntarget_link_libraries(ubiksolve pgslib_fe)', 1)
    return s
edit('src/packages/ubiksolve/src/CMakeLists.txt', ubik)
def mm(s):
    if 'any_mesh(smesh)' in s or 'any_mesh(umesh)' in s:
        s = s.replace('    type(simpl_mesh), pointer :: smesh\n', '    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: compat_box_\n', 1)
        s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "compat_box_%mesh => smesh\n          call plist%set ('mesh', compat_box_)")
        s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "compat_box_%mesh => umesh\n          call plist%set ('mesh', compat_box_)")
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: re.sub(r"(params%get\('(?:cmu|ke fraction)',\s*this%\w+,\s*)(?!default)([0-9.]+_r8\))", r"\1default=\2", s))
def addmsg(s):
    # give every %get(..., stat=stat) without errmsg an errmsg argument (petaca ABI quirk)
    if 'compat_errm_' in s:
        return s
    pat = re.compile(r"(%get\s*\([^\n]*?stat\s*=\s*stat)\s*\)")
    if not pat.search(s):
        return s
    s = pat.sub(r"\1, errmsg=compat_errm_)", s)
    # declare compat_errm_ in each procedure that uses it: after the 'integer :: stat' declaration lines
    s = re.sub(r"^([ \t]*)(integer[ \t]*::[ \t]*stat)[ \t]*$", r"\1\2\n\1character(:), allocatable :: compat_errm_", s, flags=re.M)
    return s
edit('src/truchas/flow/flow_bc_factory_type.F90', addmsg)
edit('src/truchas/flow/turbulence_models.F90', addmsg)
def hyp(s):
    if 'compat_hypre_init_' in s:
        return s
    s = s.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\n\nstatic int compat_hypre_done_ = 0;\nstatic void compat_hypre_init_(void) { if (!compat_hypre_done_) { HYPRE_Init(); compat_hypre_done_ = 1; } }\n', 1)
    s = s.replace('HYPRE_Ext_IJMatrixCreate(int ilower, int iupper, int jlower, int jupper, HYPRE_IJMatrix *matrix)\n{\n  int ierr;\n', 'HYPRE_Ext_IJMatrixCreate(int ilower, int iupper, int jlower, int jupper, HYPRE_IJMatrix *matrix)\n{\n  int ierr;\n  compat_hypre_init_();\n', 1)
    s = s.replace('HYPRE_Ext_IJVectorCreate(int jlower, int jupper, HYPRE_IJVector *vector)\n{\n  int ierr;\n', 'HYPRE_Ext_IJVectorCreate(int jlower, int jupper, HYPRE_IJVector *vector)\n{\n  int ierr;\n  compat_hypre_init_();\n', 1)
    return s
edit('src/truchas/solver/hypre_ext.c', hyp)
PYEOF
cat > "$KIT/build.sh" <<'SHEOF'
#!/bin/bash
# usage: build.sh [SOURCE_TREE]   (default: $TRUCHAS_SOURCE_DIR, /workspace/truchas or /workspace)
# Copies SOURCE_TREE to $COMPAT_ROOT/src (default /tmp/truchas-compat), applies
# build-compat patches to the copy, configures (Release) and builds it.
set -euo pipefail
SRC="${1:-}"
if [[ -z $SRC ]]; then
  for c in "${TRUCHAS_SOURCE_DIR:-}" /workspace/truchas /workspace; do
    [[ -n $c && -f $c/CMakeLists.txt && -d $c/src/truchas ]] && { SRC=$c; break; }
  done
fi
[[ -n $SRC && -f $SRC/CMakeLists.txt ]] || { echo "cannot find Truchas source tree" >&2; exit 1; }
ROOT="${COMPAT_ROOT:-/tmp/truchas-compat}"
mkdir -p "$ROOT/src"
rsync -a --delete --exclude '/.git' --exclude '/build' --exclude '/install' "$SRC"/ "$ROOT/src"/
python3 /opt/truchas-compat/compat.py "$ROOT/src"
export TRUCHAS_SOURCE_DIR="$ROOT/src" TRUCHAS_BUILD_DIR="$ROOT/build" TRUCHAS_INSTALL_DIR="$ROOT/install"
[[ -f $ROOT/build/CMakeCache.txt ]] || /opt/truchas-tools/configure-truchas.sh Release > "$ROOT/configure.log" 2>&1 || { tail -40 "$ROOT/configure.log"; exit 1; }
/opt/truchas-tools/build-truchas.sh > "$ROOT/build.log" 2>&1 || { grep -n -A8 FAILED "$ROOT/build.log" | head -80; exit 1; }
ls "$ROOT"/build/src/truchas/t-* | head -1
SHEOF
cat > "$KIT/run.sh" <<'SHEOF'
#!/bin/bash
# usage: run.sh NPROCS INPUT.inp [extra truchas args]   (run from the deck's directory)
set -euo pipefail
NP=$1; shift
ROOT="${COMPAT_ROOT:-/tmp/truchas-compat}"
EXE=$(ls "$ROOT"/build/src/truchas/t-* | head -1)
exec mpirun --allow-run-as-root --oversubscribe -np "$NP" "$EXE" "$@"
SHEOF
chmod +x "$KIT/build.sh" "$KIT/run.sh"
echo "installed $KIT"
