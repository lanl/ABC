#!/bin/bash
# Environment setup. The image already provides the toolchain and TPLs.
# This installs an optional helper that builds this (2018-vintage) Truchas
# tree against the image's modern compiler/TPL stack by applying build-only
# compatibility shims to a scratch copy of the source (the tree itself is
# never modified).
set -euo pipefail

HELPER_DIR=/tmp/truchas-compat
mkdir -p "$HELPER_DIR"

cat > "$HELPER_DIR/port.py" <<'PYEOF'
import sys, os, re
root = sys.argv[1]
def edit(rel, pairs, regex=False):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        return
    t = open(p, errors='surrogateescape').read()
    for a, b in pairs:
        t = re.sub(a, b, t, flags=re.M) if regex else t.replace(a, b)
    open(p, 'w', errors='surrogateescape').write(t)
edit('CMakeLists.txt', [
    (r'^\s*find_package\(Exodus\s+"514"\)', 'find_package(Exodus)'),
    (r'^\s*find_package\(SWIG\)', 'set(SWIG_FOUND TRUE)\nset(SWIG_VERSION 2.0)'),
    (r'^\s*find_package\(NumPy\)', ''),
    (r'^\s*add_subdirectory\(test\)', ''),
], regex=True)
edit('src/CMakeLists.txt', [
    (r'^\s*add_subdirectory\(tools\)', ''),
    (r'^\s*add_subdirectory\(python\)', ''),
], regex=True)
edit('src/packages/danu/src/CMakeLists.txt', [(r'^(\s*)add_subdirectory\(python\)', r'\1#')], regex=True)
edit('src/packages/danu/src/danu_dataset.h', [
    (r'^herr_t danu_data_read_int\(', 'hid_t danu_data_read_int('),
    (r'^herr_t danu_data_read_strings\(', 'hid_t danu_data_read_strings('),
    (r'^herr_t danu_data_read_strings2\(', 'hid_t danu_data_read_strings2('),
], regex=True)
edit('src/packages/danu/src/danu_link.h', [(r'^herr_t danu_link_create_', 'hid_t danu_link_create_')], regex=True)
edit('src/packages/danu/src/danu_mesh.h', [
    (r'^herr_t mesh_create_coordinates\(', 'hid_t mesh_create_coordinates('),
    (r'^hid_t\s+mesh_create_connectivity\(', 'herr_t mesh_create_connectivity('),
], regex=True)
edit('src/truchas/distributed_mesh/mesh_manager.F90', [
    ("call plist%set ('mesh', any_mesh(smesh))", "block; type(any_mesh) :: am; am%mesh => smesh; call plist%set ('mesh', am); end block"),
    ("call plist%set ('mesh', any_mesh(umesh))", "block; type(any_mesh) :: am; am%mesh => umesh; call plist%set ('mesh', am); end block"),
    ("call plist%set ('mesh', any_mesh())", "block; type(any_mesh) :: am; call plist%set ('mesh', am); end block"),
])
edit('src/truchas/flow/algebraic_turb_model_type.F90', [
    ("params%get('cmu', this%cmu, 0.05_r8)", "params%get('cmu', this%cmu, default=0.05_r8)"),
    ("params%get('ke fraction', this%ke_fraction, 0.1_r8)", "params%get('ke fraction', this%ke_fraction, default=0.1_r8)"),
])
edit('src/truchas/flow/turbulence_models.F90', [
    ("    call pp%get('type', model, stat=stat)\n", "    stat = 1\n    if (pp%is_parameter('type')) call pp%get('type', model, stat=stat)\n"),
])
p = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(p):
    t = open(p).read()
    if 'HYPRE_Init()' not in t:
        t = t.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\nstatic void lanl_hypre_init(void) { static int done = 0; if (!done) { HYPRE_Init(); done = 1; } }\n', 1)
        t = t.replace('  ierr = HYPRE_IJMatrixCreate(', '  lanl_hypre_init();\n  ierr = HYPRE_IJMatrixCreate(')
        t = t.replace('  ierr = HYPRE_IJVectorCreate(', '  lanl_hypre_init();\n  ierr = HYPRE_IJVectorCreate(')
        open(p, 'w').write(t)
os.makedirs(os.path.join(root, 'config'), exist_ok=True)
open(os.path.join(root, 'config', 'linux-gcc.cmake'), 'w').write('''set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "Fortran compile flags")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "C compile flags")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1.0 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE PATH "")
set(HDF5_C_COMPILER_EXECUTABLE /opt/truchas-tpl/bin/h5pcc CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
PYEOF

cat > "$HELPER_DIR/build.sh" <<'SHEOF'
#!/bin/bash
# Usage: /tmp/truchas-compat/build.sh [SOURCE_DIR]
# Copies SOURCE_DIR (default: /workspace) to /tmp/truchas-compat/src, applies
# build-only compatibility shims, configures and builds the truchas executable
# in /tmp/truchas-compat/build. Prints the executable path on success.
set -euo pipefail
SRC=${1:-/workspace}
[[ -f $SRC/CMakeLists.txt ]] || SRC=$SRC/truchas
H=/tmp/truchas-compat
mkdir -p "$H/src"
rsync -a --delete --exclude .git --exclude build --exclude install "$SRC/" "$H/src/"
python3 "$H/port.py" "$H/src"
export TRUCHAS_SOURCE_DIR=$H/src TRUCHAS_BUILD_DIR=$H/build TRUCHAS_INSTALL_DIR=$H/install
[[ -f $H/build/CMakeCache.txt ]] || /opt/truchas-tools/configure-truchas.sh Release > "$H/configure.log" 2>&1
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$H/build.log" 2>&1
/opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$H/build.log" 2>&1 || { grep -A20 '^FAILED' "$H/build.log" | head -60; exit 1; }
ls "$H"/build/src/truchas/t-*
SHEOF
chmod +x "$HELPER_DIR/build.sh"
echo "build_env: helper installed at $HELPER_DIR/build.sh"
