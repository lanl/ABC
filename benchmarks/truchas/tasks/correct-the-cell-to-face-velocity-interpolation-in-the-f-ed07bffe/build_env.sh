#!/bin/bash
# Environment setup: installs an optional helper, truchas-scratch-build, that
# builds this older Truchas checkout against the container's TPL stack.
# The source tree is copied to a scratch area first, so the copy is the only
# thing changed. Every other part of the image is already self-contained.
set -u
HELPER_DIR=/usr/local/bin
mkdir -p /opt/truchas-compat 2>/dev/null || true
COMPAT_DIR=/opt/truchas-compat
[[ -w $COMPAT_DIR ]] || COMPAT_DIR="${TMPDIR:-/tmp}/truchas-compat"
mkdir -p "$COMPAT_DIR"
cat > "$COMPAT_DIR/compat.py" <<'PYEOF'
import re, sys, os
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
    s = s.replace('find_package(PythonLibs REQUIRED)', '')
    s = s.replace('find_package(NumPy)', '')
    s = re.sub(r'# SWIG program\n.*?(?=\n# -{5,})', '', s, flags=re.S)
    s = re.sub(r'^add_subdirectory\(test\)', '', s, flags=re.M)
    i = s.find('# HDF5 library'); j = s.find('# NetCDF library')
    if i >= 0 and j > i:
        s = s[:i] + '''# HDF5 library
set(HDF5_FOUND True)
set(HDF5_IS_PARALLEL True)
set(HDF5_VERSION 1.14.4)
set(HDF5_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(HDF5_C_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(HDF5_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so)
set(HDF5_C_LIBRARIES ${HDF5_LIBRARIES})
set(HDF5_HL_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so)
add_library(hdf5 INTERFACE)
target_link_libraries(hdf5 INTERFACE ${HDF5_LIBRARIES} MPI::MPI_C)
target_include_directories(hdf5 INTERFACE ${HDF5_INCLUDE_DIRS})

''' + s[j:]
    s = s.replace('find_package(Exodus "514")', '''set(EXODUS_FOUND True)
set(EXODUS_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(EXODUS_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libexodus.so ${NETCDF_C_LIBRARIES})
add_library(exodus UNKNOWN IMPORTED)
set_target_properties(exodus PROPERTIES IMPORTED_LOCATION "${TRUCHAS_TPL_DIR}/lib/libexodus.so"
  INTERFACE_INCLUDE_DIRECTORIES "${EXODUS_INCLUDE_DIRS}" INTERFACE_LINK_LIBRARIES "${NETCDF_C_LIBRARIES}")''')
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\((python|tools)\)', '', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))

def danu_ds(s):
    s = re.sub(r'^(\s*)hid_t(\s+danu_data_read_(int|strings|strings2)\s*\()', r'\1herr_t\2', s, flags=re.M)
    return s
edit('src/packages/danu/src/dataset.c', danu_ds)
edit('src/packages/danu/src/link.c', lambda s: re.sub(r'^hid_t(\s+danu_link_create_)', r'herr_t\1', s, flags=re.M))
edit('src/packages/danu/src/mesh.c', lambda s: re.sub(r'^hid_t(\s+mesh_create_coordinates\s*\()', r'herr_t\1', re.sub(r'^herr_t(\s+mesh_create_connectivity\s*\()', r'hid_t\1', s, flags=re.M), flags=re.M))
edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: re.sub(r"(params%get\('(cmu|ke fraction)',\s*this%\w+,\s*)(0\.)", r"\1default=\3", s))

def mm(s):
    s = re.sub(r"call plist%set \('mesh', any_mesh\((smesh|umesh)\)\)", r"box%mesh => \1; call plist%set ('mesh', box)", s)
    if 'type(any_mesh) :: box' not in s:
        s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: box\n", 1)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
if True:
    open(cfg, 'w').write('''set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "Fortran compile flags")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -Wno-implicit-function-declaration" CACHE STRING "C compile flags")
''')

def pr93762(s):
    if 'compat_errmsg' in s or 'stat=stat)' not in s or '%get' not in s:
        return s
    s2 = re.sub(r"(call \w+%get\([^\n]*?), stat=stat\)", r"\1, stat=stat, errmsg=compat_errmsg)", s)
    if s2 == s:
        return s
    s2 = re.sub(r"^(\s*)integer :: stat\b(.*)$", r"\1integer :: stat\2\n\1character(:), allocatable :: compat_errmsg", s2, flags=re.M)
    return s2
edit('src/truchas/flow/turbulence_models.F90', pr93762)
edit('src/truchas/flow/flow_bc_factory_type.F90', pr93762)

def hyp(s):
    if 'compat_hypre_init' in s:
        return s
    s = s.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\nstatic void compat_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(', '  compat_hypre_init();\n  ierr = HYPRE_IJMatrixCreate(')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(', '  compat_hypre_init();\n  ierr = HYPRE_IJVectorCreate(')
    return s
edit('src/truchas/solver/hypre_ext.c', hyp)
PYEOF
cat > "$COMPAT_DIR/truchas-scratch-build" <<EOF
#!/bin/bash
# usage: truchas-scratch-build [SOURCE_TREE] [SCRATCH_DIR]
# Copies SOURCE_TREE (default /workspace or /workspace/truchas) to SCRATCH_DIR/src (default /tmp/truchas-scratch),
# applies build-compatibility tweaks to that copy only, configures, builds, and prints the executable path.
set -euo pipefail
src=\${1:-}
if [[ -z \$src ]]; then
  if [[ -d /workspace/src/truchas ]]; then src=/workspace; else src=/workspace/truchas; fi
fi
work=\${2:-/tmp/truchas-scratch}
mkdir -p "\$work/src"
rsync -a --delete --exclude .git "\$src/" "\$work/src/"
python3 "$COMPAT_DIR/compat.py" "\$work/src"
export TRUCHAS_SOURCE_DIR="\$work/src" TRUCHAS_BUILD_DIR="\$work/build" TRUCHAS_INSTALL_DIR="\$work/install"
[[ -f \$work/build/CMakeCache.txt ]] || /opt/truchas-tools/configure-truchas.sh Release > "\$work/configure.log" 2>&1
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "\$work/build.log" 2>&1 || true
ok=0
for i in 1 2 3; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe >> "\$work/build.log" 2>&1; then ok=1; break; fi
done
if [[ \$ok -ne 1 ]]; then grep -n -A12 'FAILED' "\$work/build.log" | head -80; exit 1; fi
ls "\$work"/build/src/truchas/t-*
EOF
chmod +x "$COMPAT_DIR/truchas-scratch-build"
if [[ -w $HELPER_DIR ]]; then
  ln -sf "$COMPAT_DIR/truchas-scratch-build" "$HELPER_DIR/truchas-scratch-build"
fi
exit 0
