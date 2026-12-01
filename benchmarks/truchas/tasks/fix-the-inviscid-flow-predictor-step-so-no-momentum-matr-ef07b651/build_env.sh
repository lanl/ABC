#!/bin/bash
# Environment setup. The image is self-contained; this only installs an
# optional convenience helper that builds this (2018-era) Truchas tree against
# the container's newer toolchain/TPLs in a scratch copy.
set -u
HELPER_DIR=/opt/truchas-tools
[ -w "$HELPER_DIR" ] || HELPER_DIR="${HOME:-/tmp}/bin"
mkdir -p "$HELPER_DIR" 2>/dev/null || exit 0
cat > "$HELPER_DIR/abc-runner-compat-shim.py" <<'PYEOF'
import os, re, sys, shutil
root = sys.argv[1]
def rd(p):
    with open(os.path.join(root, p), errors='surrogateescape') as f: return f.read()
def wr(p, s):
    with open(os.path.join(root, p), 'w', errors='surrogateescape') as f: f.write(s)
def sub(p, old, new, regex=False):
    fp = os.path.join(root, p)
    if not os.path.isfile(fp): return
    s = rd(p)
    s2 = re.sub(old, new, s, flags=re.M) if regex else s.replace(old, new)
    if s2 != s: wr(p, s2)

base = os.path.join(root, 'config', 'gcc-opt.cmake')
cfg = open(base).read() if os.path.isfile(base) else ''
cfg = cfg.replace('"-fimplicit-none -ffree-line-length-none"', '"-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch"')
cfg += '''
set(PYTHON_EXECUTABLE /usr/bin/python3 CACHE FILEPATH "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE PATH "")
set(NUMPY_INCLUDE_DIRS /usr/include/python3.10/numpy CACHE PATH "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE TRUE CACHE BOOL "")
set(HDF5_C_COMPILER_NO_INTERROGATE TRUE CACHE BOOL "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(HDF5_C_HL_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "")
'''
wr('config/linux-gcc.cmake', cfg)

sub('CMakeLists.txt', 'message(FATAL_ERROR "Could NOT find a suitable swig executable")', 'message(STATUS "SWIG not required")')
sub('CMakeLists.txt', r'^add_subdirectory\(test\)', '#add_subdirectory(test)', True)
sub('src/CMakeLists.txt', r'^add_subdirectory\(tools\)', '#add_subdirectory(tools)', True)
sub('src/CMakeLists.txt', r'^add_subdirectory\(python\)', '#add_subdirectory(python)', True)
sub('src/packages/danu/CMakeLists.txt', r'^set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)', True)
sub('cmake/Modules/FindExodus.cmake', 'find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)')
sub('cmake/Modules/FindExodus.cmake', 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')
sub('src/packages/danu/src/danu_dataset.h', r'^herr_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(', r'hid_t \1(', True)
sub('src/packages/danu/src/danu_link.h', r'^herr_t (danu_link_create_soft|danu_link_create_hard|danu_link_create_external)\(', r'hid_t \1(', True)
sub('src/packages/danu/src/danu_mesh.h', r'^herr_t mesh_create_coordinates\(', 'hid_t mesh_create_coordinates(', True)
sub('src/packages/danu/src/danu_mesh.h', r'^hid_t\s+mesh_create_connectivity\(', 'herr_t mesh_create_connectivity(', True)

mm = 'src/truchas/distributed_mesh/mesh_manager.F90'
if os.path.isfile(os.path.join(root, mm)):
    s = rd(mm)
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "am_%mesh => smesh; call plist%set ('mesh', am_)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "am_%mesh => umesh; call plist%set ('mesh', am_)")
    s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', am_)")
    # declare am_ in each subroutine that uses it
    out = []; lines = s.split('\n'); i = 0
    while i < len(lines):
        out.append(lines[i])
        m = re.match(r'^\s*(recursive\s+)?subroutine\s+\w+', lines[i], re.I)
        if m:
            j = i + 1; body = []
            while j < len(lines) and not re.match(r'^\s*end\s+subroutine', lines[j], re.I):
                body.append(lines[j]); j += 1
            if any('am_' in b for b in body) and not any('type(any_mesh) :: am_' in b for b in body):
                k = 0
                while k < len(body) and not re.match(r'^\s*(integer|logical|real|character|type\s*\(|class\s*\()', body[k], re.I):
                    k += 1
                body.insert(k, '    type(any_mesh) :: am_')
            out.extend(body); i = j; continue
        i += 1
    wr(mm, '\n'.join(out))

hx = 'src/truchas/solver/hypre_ext.c'
if os.path.isfile(os.path.join(root, hx)):
    s = rd(hx)
    if 'abcrunner_hypre_init' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\n\nstatic void abcrunner_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
        s = re.sub(r'(HYPRE_Ext_IJ(?:Matrix|Vector)Create\([^)]*\)\s*\{\n)', r'\1  abcrunner_hypre_init();\n', s)
        wr(hx, s)

get_pos = re.compile(r'(%get\s*\(\s*(?:\'[^\']*\'|"[^"]*")\s*,\s*[\w%]+(?:\([^()]*\))?\s*,(?!\s*(?:default|stat|errmsg)\s*=)\s*)([^,()]+(?:\([^()]*\))?\s*\))')
get_stat = re.compile(r'^(\s*)(call\s+[\w%]+%get\s*\(.*,\s*stat\s*=\s*\w+)\s*\)\s*$')
for d, _, fs in os.walk(os.path.join(root, 'src')):
    for fn in fs:
        if not fn.endswith(('.F90', '.f90')): continue
        p = os.path.join(d, fn)
        with open(p, errors='surrogateescape') as f: s = f.read()
        if '%get' not in s: continue
        lines = s.split('\n'); ch = False
        for n, l in enumerate(lines):
            if l.lstrip().startswith('!'): continue
            l2 = get_pos.sub(r'\1default=\2', l)
            m = get_stat.match(l2)
            if m and 'errmsg' not in l2:
                l2 = m.group(1) + 'block; character(:), allocatable :: abcrunner_em; ' + m.group(2) + ', errmsg=abcrunner_em); end block'
            if l2 != l: lines[n] = l2; ch = True
        if ch:
            with open(p, 'w', errors='surrogateescape') as f: f.write('\n'.join(lines))
PYEOF
cat > "$HELPER_DIR/build-compat.sh" <<'EOF'
#!/bin/bash
# usage: build-compat.sh <truchas-source-tree> <scratch-dir>
# Copies the tree to <scratch-dir>/src, applies container-compatibility
# adjustments (build system / TPL API drift only), configures and builds.
# Prints the path of the truchas executable on success.
set -euo pipefail
src=$(cd "$1" && pwd); scr=$(mkdir -p "$2" && cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
rsync -a --delete --exclude .git "$src/" "$scr/src/"
python3 "$here/abc-runner-compat-shim.py" "$scr/src"
export TRUCHAS_SOURCE_DIR="$scr/src" TRUCHAS_BUILD_DIR="$scr/build" TRUCHAS_INSTALL_DIR="$scr/install"
[ -f "$scr/build/CMakeCache.txt" ] || /opt/truchas-tools/configure-truchas.sh Release > "$scr/configure.log" 2>&1
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$scr/build.log" 2>&1
/opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$scr/build.log" 2>&1 || \
  /opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$scr/build.log" 2>&1
ls "$scr"/build/src/truchas/t-*
EOF
chmod +x "$HELPER_DIR/build-compat.sh" 2>/dev/null || true
exit 0
