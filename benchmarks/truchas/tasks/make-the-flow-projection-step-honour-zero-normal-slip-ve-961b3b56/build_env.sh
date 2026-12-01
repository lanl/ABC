#!/bin/bash
# Environment setup for this task. Installs a helper, truchas-compat-build, that
# builds this legacy Truchas tree with the container's toolchain and TPLs.
set -euo pipefail
TMPH="$(mktemp)"
cat > "$TMPH" <<'HELPER_EOF'
#!/bin/bash
# truchas-compat-build: build a Truchas tree of this (2018) vintage in this container.
# The stock /opt/truchas-tools/configure-truchas.sh cannot configure this old tree
# (no config/linux-gcc.cmake, Python-2-era CMake, newer HDF5/Hypre/Petaca TPLs).
# This helper copies the tree to a scratch location, applies toolchain-compatibility
# shims to the COPY only (your tree is never modified), configures and builds it.
#
# usage: truchas-compat-build [SRC_DIR] [OUT_DIR]
#   SRC_DIR defaults to /workspace/truchas, or /workspace if that is the tree.
#   OUT_DIR defaults to /tmp/truchas-compat. The executable path is printed last.
#
# Run a case with e.g.:  mpirun --oversubscribe -np 2 <exe> case.inp
set -uo pipefail
SRC="${1:-}"
if [ -z "$SRC" ]; then
  if [ -f /workspace/truchas/src/truchas/flow/flow_projection_type.F90 ]; then SRC=/workspace/truchas; else SRC=/workspace; fi
fi
OUT="${2:-/tmp/truchas-compat}"
# Apply build-compatibility shims (for this container's toolchain/TPLs) to a COPY of a Truchas tree.
# Usage: apply_compat_shims <truchas-src-copy>
apply_compat_shims() {
  local d="$1"
  python3 - "$d" <<'PYEOF'
import sys, os, re, glob
d = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(d, rel)
    if not os.path.exists(p): return
    s = open(p, encoding='latin-1').read()
    t = fn(s)
    if t != s: open(p, 'w', encoding='latin-1').write(t)
def top(s):
    s = s.replace('find_package(PythonLibs REQUIRED)', 'find_package(PythonLibs)')
    s = s.replace('find_package(NumPy)', '#find_package(NumPy)')
    s = s.replace('find_package(Exodus "514")', 'find_package(Exodus)')
    s = s.replace('if(NOT SWIG_FOUND)\n  message(FATAL_ERROR', 'if(FALSE)\n  message(FATAL_ERROR')
    s = re.sub(r'^add_subdirectory\(test\)\s*$', '#add_subdirectory(test)', s, flags=re.M)
    return s
edit('CMakeLists.txt', top)
def srcl(s):
    s = re.sub(r'^add_subdirectory\(python\)', '#add_subdirectory(python)', s, flags=re.M)
    s = re.sub(r'^add_subdirectory\(tools\)', '#add_subdirectory(tools)', s, flags=re.M)
    return s
edit('src/CMakeLists.txt', srcl)
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))
def dset(s):
    for n in ['danu_data_read_int(', 'danu_data_read_strings(', 'danu_data_read_strings2(']:
        s = re.sub(r'^herr_t\s+' + re.escape(n), 'hid_t ' + n, s, flags=re.M)
    return s
edit('src/packages/danu/src/danu_dataset.h', dset)
edit('src/packages/danu/src/danu_link.h', lambda s: re.sub(r'^herr_t\s+danu_link_create_', 'hid_t danu_link_create_', s, flags=re.M))
def dmesh(s):
    s = re.sub(r'^herr_t\s+mesh_create_coordinates\(', 'hid_t mesh_create_coordinates(', s, flags=re.M)
    s = re.sub(r'^hid_t\s+mesh_create_connectivity\(', 'herr_t mesh_create_connectivity(', s, flags=re.M)
    return s
edit('src/packages/danu/src/danu_mesh.h', dmesh)
def mm(s):
    if 'any_mesh(smesh)' not in s and 'any_mesh(umesh)' not in s: return s
    s = s.replace('    type(simpl_mesh), pointer :: smesh\n', '    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: boxed_mesh_\n', 1)
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "boxed_mesh_%mesh => smesh\n          call plist%set ('mesh', boxed_mesh_)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "boxed_mesh_%mesh => umesh\n          call plist%set ('mesh', boxed_mesh_)")
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
def hx(s):
    if 'HYPRE_Initialized()' in s: return s
    s = s.replace('  int ierr;\n  ierr = HYPRE_IJMatrixCreate(', '  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(')
    s = s.replace('  int ierr;\n  ierr = HYPRE_IJVectorCreate(', '  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(')
    return s
edit('src/truchas/solver/hypre_ext.c', hx)
# petaca API: positional default -> default=, and stat without errmsg segfaults
getpos = re.compile(r'''(%get\s*\(\s*['"][^'"\n]*['"]\s*,\s*[A-Za-z_%()0-9]+\s*,\s*)(?![a-z_]+\s*=)([^=\n]*\)\s*)$''', re.M)
for p in glob.glob(os.path.join(d, 'src/truchas/flow/*.F90')):
    rel = os.path.relpath(p, d)
    def fl(s):
        s = getpos.sub(lambda m: m.group(1) + 'default=' + m.group(2), s)
        if re.search(r'%get\([^\n]*?,\s*stat\s*=\s*stat\s*\)', s):
            s = re.sub(r'(%get\([^\n]*?),\s*stat\s*=\s*stat\s*\)', r'\1, stat=stat, errmsg=pl_errmsg_)', s)
            s = re.sub(r'^(\s*)integer :: stat(, i)?\s*$', lambda m: m.group(0) + '\n' + m.group(1) + 'character(:), allocatable :: pl_errmsg_', s, flags=re.M)
        return s
    edit(rel, fl)
PYEOF
  [ -f "$d/config/linux-gcc.cmake" ] || cp "$d/config/gcc-opt.cmake" "$d/config/linux-gcc.cmake"
}

# Usage: compat_configure_build <truchas-src-copy> <build-dir> <install-dir>
compat_configure_build() {
  local s="$1" b="$2" i="$3"
  TRUCHAS_SOURCE_DIR="$s" TRUCHAS_BUILD_DIR="$b" TRUCHAS_INSTALL_DIR="$i" \
    /opt/truchas-tools/configure-truchas.sh Release >"$b.configure1.log" 2>&1 || true
  cmake "$b" \
    -DHDF5_hdf5_LIBRARY_RELEASE=/opt/truchas-tpl/lib/libtruchas-hdf5.so \
    -DHDF5_hdf5_hl_LIBRARY_RELEASE=/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so \
    -DEXODUS_LIBRARY=/opt/truchas-tpl/lib/libexodus.so \
    "-DCMAKE_Fortran_FLAGS=-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz" \
    "-DCMAKE_C_FLAGS=-fcommon -Wno-implicit-function-declaration -DH5_USE_18_API" \
    >"$b.configure2.log" 2>&1 || return 1
  # The legacy CMake has incomplete Fortran module dependencies between some
  # vendored packages, so a parallel build can race; keep going, then retry.
  TRUCHAS_BUILD_DIR="$b" /opt/truchas-tools/build-truchas.sh -- -k 0 >"$b.build0.log" 2>&1 && return 0
  TRUCHAS_BUILD_DIR="$b" /opt/truchas-tools/build-truchas.sh -- -k 0 >"$b.build1.log" 2>&1 && return 0
  TRUCHAS_BUILD_DIR="$b" /opt/truchas-tools/build-truchas.sh >"$b.build.log" 2>&1 || return 1
}


mkdir -p "$OUT/src"
rsync -a --delete --exclude .git --exclude '/build*/' --exclude '/install/' "$SRC/" "$OUT/src/" || exit 1
apply_compat_shims "$OUT/src" || exit 1
mkdir -p "$OUT/build" "$OUT/install"
if ! compat_configure_build "$OUT/src" "$OUT/build" "$OUT/install"; then
  echo "build failed; see $OUT/build.build.log" >&2
  grep -E -A8 "^FAILED" "$OUT/build.build.log" 2>/dev/null | head -60 >&2
  exit 1
fi
for c in "$OUT"/build/src/truchas/t-*; do [ -f "$c" ] && [ -x "$c" ] && EXE="$c"; done
echo "${EXE:?executable not found}"
HELPER_EOF
for DEST in /usr/local/bin /opt/truchas-tools; do
  if [ -d "$DEST" ] && [ -w "$DEST" ]; then
    cp "$TMPH" "$DEST/truchas-compat-build" && chmod +x "$DEST/truchas-compat-build" && echo "installed $DEST/truchas-compat-build"
  fi
done
rm -f "$TMPH"
