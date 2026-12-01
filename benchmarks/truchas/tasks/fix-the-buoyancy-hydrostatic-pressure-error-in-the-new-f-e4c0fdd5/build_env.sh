#!/bin/bash
# Environment setup: install an optional helper that builds a private,
# container-compatible copy of the Truchas tree (this 2018-era source does not
# configure against the image's newer TPL stack without small adjustments).
set -euo pipefail
DEST=/opt/truchas-compat
mkdir -p "$DEST"
cat > "$DEST/compat.py" <<'COMPAT_EOF'
import os, re, sys
root = sys.argv[1]
def P(rel): return os.path.join(root, rel)
def edit(rel, fn):
    p = P(rel)
    if not os.path.isfile(p): return
    s = open(p).read(); t = fn(s)
    if t != s: open(p, 'w').write(t)
def sub(pat, rep, flags=re.M):
    return lambda s: re.sub(pat, rep, s, flags=flags)

open(P('config/linux-gcc.cmake'), 'w').write('''
set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -ffp-contract=off" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -fcommon -ffp-contract=off" CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/include CACHE STRING "")
''')
edit('CMakeLists.txt', lambda s: re.sub(r'^find_package\(PythonLibs REQUIRED\)', '#&', s, flags=re.M))
edit('CMakeLists.txt', lambda s: s.replace('find_package(PythonLibs REQUIRED)', '#find_package(PythonLibs REQUIRED)', 1) if not re.search(r'^#find_package\(PythonLibs', s, re.M) else s)
edit('CMakeLists.txt', sub(r'^find_package\(Exodus "\d+"\)', 'find_package(Exodus)'))
edit('CMakeLists.txt', sub(r'^(\s*message\(FATAL_ERROR "Could NOT find a suitable swig executable"\))', r'#\1'))
edit('CMakeLists.txt', sub(r'^add_subdirectory\(test\)', '#add_subdirectory(test)'))
edit('src/CMakeLists.txt', sub(r'^add_subdirectory\((tools|python)\)', r'#add_subdirectory(\1)'))
edit('src/packages/danu/CMakeLists.txt', sub(r'^set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)'))
def danu_hdr(s):
    for f in ['danu_data_read_int','danu_data_read_strings','danu_data_read_strings2',
              'danu_link_create_soft','danu_link_create_hard','danu_link_create_external',
              'mesh_create_coordinates','mesh_create_connectivity']:
        s = re.sub(r'^herr_t(\s+)%s\(' % f, r'hid_t\1%s(' % f, s, flags=re.M)
    return s
for h in ['danu_dataset.h','danu_link.h','danu_mesh.h','mesh.c']:
    edit('src/packages/danu/src/' + h, danu_hdr)
edit('src/packages/ubiksolve/src/CMakeLists.txt',
     lambda s: s if 'target_link_libraries(ubiksolve pgslib_fe)' in s else
     s.replace('add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)',
               'add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)\ntarget_link_libraries(ubiksolve pgslib_fe)'))
edit('src/truchas/flow/algebraic_turb_model_type.F90',
     sub(r"(%get\('(cmu|ke fraction)',\s*this%\w+,\s*)([0-9.]+_r8\))", r'\1default=\3'))
def mm(s):
    if 'any_mesh(smesh)' not in s and 'any_mesh(umesh)' not in s: return s
    s = s.replace('    type(simpl_mesh), pointer :: smesh\n', '    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: amesh__\n', 1)
    s = re.sub(r"^(\s*)call plist%set \('mesh', any_mesh\((\w+)\)\)", r"\1amesh__%mesh => \2\n\1call plist%set ('mesh', amesh__)", s, flags=re.M)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
def errm(s):
    if 'stat=stat)' not in s: return s
    s = re.sub(r'^(\s*)integer :: stat\n', r'\1integer :: stat\n\1character(:), allocatable :: pl_errmsg__\n', s, flags=re.M)
    s = re.sub(r'(%get\([^\n]*?), stat=stat\)', r'\1, stat=stat, errmsg=pl_errmsg__)', s)
    return s
edit('src/truchas/flow/turbulence_models.F90', errm)
edit('src/truchas/flow/flow_bc_factory_type.F90', errm)
def hyp(s):
    if 'HYPRE_Initialize()' in s: return s
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
    return s
edit('src/truchas/solver/hypre_ext.c', hyp)
edit('src/truchas/setup/initialize/init_module.F90',
     sub(r'^(\s*eps = )2\*epsilon\(1\.0_r8\)', r'\g<1>100*epsilon(1.0_r8)'))
COMPAT_EOF
cat > "$DEST/build-copy.sh" <<'HELPER_EOF'
#!/bin/bash
# usage: build-copy.sh [SOURCE_TREE] [SCRATCH_DIR]
# Copies SOURCE_TREE (default /workspace/truchas or /workspace) to SCRATCH_DIR,
# applies build-compatibility adjustments to the copy only, configures and
# builds Truchas, and prints the path of the executable on the last line.
set -euo pipefail
SRC="${1:-}"
if [[ -z "$SRC" ]]; then
  if [[ -f /workspace/truchas/CMakeLists.txt ]]; then SRC=/workspace/truchas; else SRC=/workspace; fi
fi
OUT="${2:-/tmp/truchas-compat-build}"
mkdir -p "$OUT/src"
rsync -a --delete --exclude=.git "$SRC"/ "$OUT/src"/
python3 /opt/truchas-compat/compat.py "$OUT/src"
export TRUCHAS_SOURCE_DIR="$OUT/src" TRUCHAS_BUILD_DIR="$OUT/build" TRUCHAS_INSTALL_DIR="$OUT/install"
[[ -f "$OUT/build/CMakeCache.txt" ]] || /opt/truchas-tools/configure-truchas.sh Release > "$OUT/configure.log" 2>&1 || { tail -30 "$OUT/configure.log"; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$OUT/build.log" 2>&1 || { grep -E "FAILED|Error" -A5 "$OUT/build.log" | head -60; exit 1; }
ls "$OUT"/build/src/truchas/t-* | head -1
HELPER_EOF
chmod +x "$DEST/build-copy.sh"
echo "installed $DEST/build-copy.sh"
