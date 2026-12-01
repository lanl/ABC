#!/bin/bash
# Installs a helper that builds a scratch copy of a Truchas tree of this
# (2019) vintage against the prebuilt third-party libraries in this image.
# The stock /opt/truchas-tools/configure-truchas.sh cannot configure this
# revision directly; the helper applies build-compatibility tweaks to a copy
# and never modifies the tree it is given.
set -u
DEST=/tmp/truchas-compat
mkdir -p "$DEST" 2>/dev/null || exit 0

cat > "$DEST/compat.py" <<'PYEOF'
#!/usr/bin/env python3
import os, re, sys

root = sys.argv[1]

def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    with open(p, errors='surrogateescape') as f:
        s = f.read()
    t = fn(s)
    if t != s:
        with open(p, 'w', errors='surrogateescape') as f:
            f.write(t)

edit('CMakeLists.txt', lambda s: s
     .replace('find_package(PythonLibs REQUIRED)', 'find_package(PythonLibs)')
     .replace('if(NOT SWIG_FOUND)', 'if(FALSE)'))

edit('cmake/Modules/FindNumPy.cmake', lambda s: s
     .replace('print numpy.get_include()', 'print(numpy.get_include())')
     .replace('print numpy.__version__', 'print(numpy.__version__)'))

edit('cmake/Modules/FindExodus.cmake', lambda s: s
     .replace('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)',
              'set(EXODUS_VERSION 825)'))

edit('src/CMakeLists.txt', lambda s: re.sub(r'(?m)^add_subdirectory\(python\)', '#add_subdirectory(python)', s))

edit('src/packages/danu/CMakeLists.txt', lambda s: re.sub(r'(?m)^set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)', s))

edit('src/packages/danu/src/link.c', lambda s: re.sub(r'(?m)^hid_t danu_link_create_', 'herr_t danu_link_create_', s))
edit('src/packages/danu/src/dataset.c', lambda s: re.sub(r'(?m)^\s*hid_t (danu_data_read_int|danu_data_read_strings)', r'herr_t \1', s))
edit('src/packages/danu/src/mesh.c', lambda s: re.sub(r'(?m)^hid_t mesh_create_coordinates', 'herr_t mesh_create_coordinates', s))
edit('src/packages/danu/src/danu_mesh.h', lambda s: re.sub(r'(?m)^hid_t\s+mesh_create_connectivity', 'herr_t mesh_create_connectivity', s))

edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: s
     .replace("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)")
     .replace("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)"))

def turb(s):
    if 'turb_errmsg' in s:
        return s
    s2 = s.replace("call pp%get('type', model, stat=stat)",
                   "call pp%get('type', model, stat=stat, errmsg=turb_errmsg)")
    if s2 != s:
        s2 = s2.replace("character(:), allocatable :: model\n",
                        "character(:), allocatable :: model, turb_errmsg\n", 1)
    return s2
edit('src/truchas/flow/turbulence_models.F90', turb)

def mm(s):
    if 'am_tmp' in s:
        return s
    s2 = s.replace("call plist%set ('mesh', any_mesh(smesh))",
                   "am_tmp%mesh => smesh\n          call plist%set ('mesh', am_tmp)")
    s2 = s2.replace("call plist%set ('mesh', any_mesh(umesh))",
                    "am_tmp%mesh => umesh\n          call plist%set ('mesh', am_tmp)")
    if s2 != s:
        s2 = re.sub(r'(\n(\s*)type\(simpl_mesh\), pointer :: smesh\n)',
                    r'\1\2type(any_mesh) :: am_tmp\n', s2, count=1)
    return s2
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)

def hy(s):
    if 'HYPRE_Initialized' in s:
        return s
    s = s.replace("  int ierr;\n  ierr = HYPRE_IJMatrixCreate(",
                  "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(")
    s = s.replace("  int ierr;\n  ierr = HYPRE_IJVectorCreate(",
                  "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(")
    return s
edit('src/truchas/solver/hypre_ext.c', hy)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
os.makedirs(os.path.dirname(cfg), exist_ok=True)
with open(cfg, 'w') as f:
    f.write('''set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "" FORCE)
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "" FORCE)
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
PYEOF

cat > "$DEST/build-scratch.sh" <<'SHEOF'
#!/bin/bash
# usage: build-scratch.sh [SRC_TREE] [WORK_DIR]
#   SRC_TREE defaults to /workspace (or /workspace/truchas if that is the tree)
#   WORK_DIR defaults to /tmp/truchas-scratch
# Copies SRC_TREE to WORK_DIR/src, applies build-compat tweaks to the copy,
# configures and builds the truchas executable, and prints its path.
set -euo pipefail
SRC=${1:-/workspace}
if [[ ! -f $SRC/CMakeLists.txt && -f $SRC/truchas/CMakeLists.txt ]]; then SRC=$SRC/truchas; fi
W=${2:-/tmp/truchas-scratch}
mkdir -p "$W/src"
rsync -a --delete --exclude=.git "$SRC"/ "$W/src"/
python3 /tmp/truchas-compat/compat.py "$W/src"
export TRUCHAS_SOURCE_DIR=$W/src TRUCHAS_BUILD_DIR=$W/build TRUCHAS_INSTALL_DIR=$W/install
if [[ ! -f $W/build/CMakeCache.txt ]]; then
  /opt/truchas-tools/configure-truchas.sh Release > "$W/configure.log" 2>&1 || { tail -40 "$W/configure.log"; exit 1; }
  /opt/truchas-tools/build-truchas.sh --target pgslib_fe pgslib_mpi > "$W/build0.log" 2>&1 || true
fi
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$W/build.log" 2>&1 || { grep -E "Error|error:" -A4 "$W/build.log" | head -80; exit 1; }
ls "$W"/build/src/truchas/t-*
SHEOF
chmod +x "$DEST/build-scratch.sh" "$DEST/compat.py"
exit 0
