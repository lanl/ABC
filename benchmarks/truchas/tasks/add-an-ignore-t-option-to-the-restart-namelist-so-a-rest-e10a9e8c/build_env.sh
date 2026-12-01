#!/bin/bash
# Environment setup. The image already provides compilers and libraries; the
# stock /opt/truchas-tools helper scripts do not support this 2013-era tree,
# so install an optional helper that builds it serially with gcc-11.
set -euo pipefail
HELPER_DIR=/tmp/truchas-legacy
mkdir -p "$HELPER_DIR"
cat > "$HELPER_DIR/build.sh" <<'HEOF'
#!/bin/bash
# usage: build.sh [SOURCE_DIR] [BUILD_DIR]
# Builds the truchas executable and the write_restart tool (serial, Release).
set -euo pipefail
SRC="$(cd "${1:-/workspace}" && pwd)"
[[ -f "$SRC/CMakeLists.txt" ]] || { [[ -f "$SRC/truchas/CMakeLists.txt" ]] && SRC="$SRC/truchas"; }
BLD="${2:-/tmp/truchas-legacy/build}"
EXT="$BLD-external"
mkdir -p "$BLD" /tmp/truchas-legacy/fakepy
touch /tmp/truchas-legacy/fakepy/Python.h
sed -i 's/INTERFACE OPERATOR (\.EQ\.)/INTERFACE OPERATOR (==)/' \
  "$SRC/src/packages/pgslib/src/interface/globals/pgslib_type_module.F" 2>/dev/null || true
NUMPY_INC="$(python3 -c 'import numpy; print(numpy.get_include())')"
NUMPY_VER="$(python3 -c 'import numpy; print(numpy.__version__)')"
PYLIB="$(ls /usr/lib/x86_64-linux-gnu/libpython3*.so* | head -n1)"
cat > "$BLD/legacy-cache.cmake" <<CEOF
set(CMAKE_Fortran_FLAGS "-O -ffree-line-length-none -std=legacy -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "")
set(CMAKE_C_FLAGS "-std=gnu99 -DpgiFortran" CACHE STRING "")
set(ENABLE_MPI False CACHE BOOL "")
set(ENABLE_ExternalSearch False CACHE BOOL "")
set(TruchasExternal_INSTALL_PREFIX "$EXT" CACHE PATH "")
set(PYTHON_EXECUTABLE /usr/bin/python3 CACHE FILEPATH "")
set(PYTHON_include_DIR /tmp/truchas-legacy/fakepy CACHE PATH "")
set(PYTHON_LIBRARY "$PYLIB" CACHE FILEPATH "")
set(NUMPY_INCLUDE_DIRS "$NUMPY_INC" CACHE PATH "")
set(NUMPY_VERSION "$NUMPY_VER" CACHE STRING "")
set(Truchas_PREPROCESSOR "cpp;-traditional-cpp" CACHE STRING "")
set(UbikSolve_PREPROCESSOR "cpp;-traditional-cpp" CACHE STRING "")
set(PGSLib_PREPROCESSOR "cpp;-std=c99;-C;-nostdinc" CACHE STRING "")
CEOF
if [[ ! -f "$BLD/CMakeCache.txt" ]]; then
  cmake -S "$SRC" -B "$BLD" -G "Unix Makefiles" -C "$BLD/legacy-cache.cmake" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$BLD-install" \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DBLA_VENDOR=Generic
  (cd "$BLD" && make hdf5-download)
  for f in "$BLD"/external/hdf5/*source/config/gnu-flags; do [[ -f "$f" ]] && sed -i 's/ -ansi / /' "$f"; done
  (cd "$BLD" && env -u MAKEFLAGS make -j1 hypre)
fi
J="$(getconf _NPROCESSORS_ONLN)"; (( J > 64 )) && J=64
(cd "$BLD" && make -j"$J" truchas_exe write_restart)
echo "truchas:       $(ls "$BLD"/src/truchas/t-*)"
echo "write_restart: $BLD/src/tools/post_processors/write_restart"
HEOF
chmod +x "$HELPER_DIR/build.sh"
exit 0
