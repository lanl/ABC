#!/bin/bash
# Environment setup for the BODY TEMPERATURE_FUNCTION task.
# This 2015-era Truchas tree cannot be configured by /opt/truchas-tools/configure-truchas.sh
# (no config/linux-gcc.cmake, python2-era CMake modules).  Install a helper that builds a
# serial Release executable of a given source tree in a scratch directory.
set -euo pipefail
HELPER=/usr/local/bin/build-truchas-legacy
if ! { : > "$HELPER.tmp"; } 2>/dev/null; then
  HELPER="$HOME/.local/bin/build-truchas-legacy"; mkdir -p "$(dirname "$HELPER")"
fi
rm -f /usr/local/bin/build-truchas-legacy.tmp
cat > "$HELPER" <<'HELPEREOF'
#!/bin/bash
# usage: build-truchas-legacy [SRC_TREE [WORK_DIR]]
#   SRC_TREE defaults to $TRUCHAS_SOURCE_DIR or /workspace/truchas
#   WORK_DIR defaults to /tmp/truchas-legacy
# The source tree is copied (rsync) into WORK_DIR/src, a few compiler-compatibility
# patches are applied to the COPY only, and a serial build is done in WORK_DIR/build.
# Rerunning is incremental.  Prints the path of the truchas executable on success.
set -uo pipefail
# ---- legacy Truchas (2015-era) build recipe for this container ----
# usage: legacy_build SRC_TREE WORK_DIR   -> prints path of the truchas executable on success
legacy_build() {
  local src="$1" work="$2"
  local csrc="$work/src" bld="$work/build"
  mkdir -p "$csrc" "$bld"
  rsync -a --delete --exclude '.git' --exclude '*_output' "$src"/ "$csrc"/
  python3 - "$csrc" <<'PYEOF'
import sys, os, re
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)
edit('src/packages/pgslib/src/interface/globals/pgslib_type_module.F',
     lambda s: s.replace('INTERFACE OPERATOR (.EQ.)', 'INTERFACE OPERATOR (==)'))
def mm(s):
    if 'amesh_tmp' in s:
        return s
    s2 = re.sub(r"call plist%set \('mesh', any_mesh\((\w+)\)\)",
                r"amesh_tmp%mesh => \1\n          call plist%set ('mesh', amesh_tmp)", s)
    if s2 != s:
        s2 = s2.replace("    type(simpl_mesh), pointer :: smesh\n",
                        "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: amesh_tmp\n", 1)
    return s2
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
edit('external/cmake/ExternalProject_NetCDF.cmake',
     lambda s: s if 'pgiFortran' in s else s.replace(
        'build_whitespace_string(netcdf_cppflags \n                        -O -DNDEBUG)',
        'build_whitespace_string(netcdf_cppflags \n                        -O -DNDEBUG -DpgiFortran)'))
for f in ('external/templates/hypre-build-step.sh.in', 'external/templates/hypre-install-step.sh.in'):
    edit(f, lambda s: re.sub(r'^make (all|install)', r'env -u MAKEFLAGS -u MFLAGS make \1', s, flags=re.M))
PYEOF
  mkdir -p "$bld/fakepy"
  local npinc
  npinc=$(python3 -c "import numpy;print(numpy.get_include())")
  cmake -S "$csrc" -B "$bld" -G "Unix Makefiles" -Wno-dev \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DENABLE_MPI=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DPYTHON_EXECUTABLE=/usr/bin/python3 -DNUMPY_INCLUDE_DIRS="$npinc" -DNUMPY_VERSION=1.21.5 \
    -DPYTHON_include_DIR="$bld/fakepy" -DPYTHON_LIBRARY=/usr/lib/x86_64-linux-gnu/libpython3.10.so.1 \
    -DENABLE_ExternalSearch=OFF -DCMAKE_INSTALL_PREFIX="$bld/install" \
    -DEXODUS_INCLUDE_DIR="$bld/install/external/include" \
    "-DCMAKE_Fortran_FLAGS=-fallow-argument-mismatch -fallow-invalid-boz -ffree-line-length-none" \
    "-DCMAKE_Fortran_FLAGS_RELEASE=-O2 -ffree-line-length-none" \
    "-DCMAKE_C_FLAGS=-std=gnu99 -fcommon -Wno-implicit-function-declaration -Wno-int-conversion" \
    "-DTruchas_PREPROCESSOR=cpp;-traditional-cpp" \
    "-DPGSLib_PREPROCESSOR=cpp;-std=gnu89;-C;-ffreestanding" \
    "-DUbikSolve_PREPROCESSOR=cpp;-std=gnu89;-C;-ffreestanding" \
    > "$work/configure.log" 2>&1 || { echo "configure failed; see $work/configure.log" >&2; return 1; }
  local jobs=${BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}
  (( jobs > 64 )) && jobs=64
  make -C "$bld" -k -j"$jobs" > "$work/build.log" 2>&1 || true
  make -C "$bld" truchas_exe > "$work/build-exe.log" 2>&1 || true
  local exe
  exe=$(ls "$bld"/src/truchas/t-* 2>/dev/null | head -n1)
  if [[ -z "$exe" || ! -x "$exe" ]]; then
    echo "truchas executable was not built; see $work/build.log and $work/build-exe.log" >&2
    grep -E "Error:|error:" "$work/build.log" "$work/build-exe.log" | grep -v "python\|Python" | head -40 >&2 || true
    return 1
  fi
  echo "$exe"
}

src="${1:-${TRUCHAS_SOURCE_DIR:-/workspace/truchas}}"
work="${2:-/tmp/truchas-legacy}"
src="$(cd "$src" && pwd)"
mkdir -p "$work"
legacy_build "$src" "$work"
HELPEREOF
chmod +x "$HELPER"
echo "installed $HELPER"
