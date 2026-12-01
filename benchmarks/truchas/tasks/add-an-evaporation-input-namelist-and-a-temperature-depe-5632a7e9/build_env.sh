#!/bin/bash
# Environment setup: installs a helper that builds this (2017-era) Truchas tree
# with the container's newer toolchain (gfortran 11, HDF5 1.14, no SWIG/Python
# headers). The helper copies the tree to a scratch dir, applies small
# compatibility shims to the copy only, and builds the truchas executable.
set -euo pipefail
DEST=/opt/truchas-compat
mkdir -p "$DEST" 2>/dev/null || { DEST="$HOME/.local/truchas-compat"; mkdir -p "$DEST"; }
cat > "$DEST/build-truchas-compat.sh" <<'CBEOF'
#!/bin/bash
# Usage: build-truchas-compat.sh [SOURCE_TREE (default /workspace)] [WORK_DIR (default /tmp/truchas-compat)]
# Copies SOURCE_TREE into WORK_DIR/src (with compatibility shims), configures with
# /opt/truchas-tools/configure-truchas.sh and builds truchas_exe into WORK_DIR/build.
# Prints the path to the Truchas executable on the last line. Incremental: re-running
# after an edit only rebuilds what changed.
set -- "${1:-/workspace}" "${2:-/tmp/truchas-compat}"
if [ ! -f "$1/CMakeLists.txt" ] && [ -f "$1/truchas/CMakeLists.txt" ]; then set -- "$1/truchas" "$2"; fi
set -euo pipefail
SRC_IN="$1"; WORK="$2"
mkdir -p "$WORK"
CSRC="$WORK/src"; CBLD="$WORK/build"; FAKE="$WORK/fake"
mkdir -p "$CSRC" "$CBLD" "$FAKE/bin" "$FAKE/inc" "$FAKE/exo" "$FAKE/swig"
rsync -a --delete --exclude .git --exclude '/build/' --exclude '/install/' "$SRC_IN"/ "$CSRC"/

# --- fake tools/headers only needed to satisfy configure-time checks
printf '#!/bin/sh\necho ""\necho "SWIG Version 2.0.12"\n' > "$FAKE/bin/swig"; chmod +x "$FAKE/bin/swig"
touch "$FAKE/inc/Python.h" "$FAKE/swig/swig.swg"
for f in /opt/truchas-tpl/include/*; do ln -sf "$f" "$FAKE/exo/"; done
rm -f "$FAKE/exo/exodusII.h"
sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' /opt/truchas-tpl/include/exodusII.h > "$FAKE/exo/exodusII.h"
printf '#!/bin/sh\nexec /usr/bin/ninja -w dupbuild=warn "$@"\n' > "$FAKE/bin/ninja"; chmod +x "$FAKE/bin/ninja"
PYLIB=$(ls /usr/lib/x86_64-linux-gnu/libpython3*.so* 2>/dev/null | head -1)
NPINC=$(python3 -c 'import numpy;print(numpy.get_include())' 2>/dev/null || echo /usr/include)

# --- source shims (no-ops if already applied)
D="$CSRC/src/packages/danu/src"
if [ -d "$D" ]; then
  sed -i -E 's/^hid_t( +)danu_link_create_(soft|hard|external)\(/herr_t\1danu_link_create_\2(/' "$D/link.c" || true
  sed -i -E 's/^hid_t mesh_create_coordinates\(/herr_t mesh_create_coordinates(/; s/^herr_t mesh_create_connectivity\(/hid_t mesh_create_connectivity(/' "$D/mesh.c" || true
  sed -i -E 's/^( ?)hid_t danu_data_read_int\(/\1herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings(2?)\(/herr_t danu_data_read_strings\1(/' "$D/dataset.c" || true
fi
MM="$CSRC/src/truchas/distributed_mesh/mesh_manager.F90"
if [ -f "$MM" ]; then
python3 - "$MM" <<'PY'
import sys,re
p=sys.argv[1]; s=open(p).read(); o=s
s=s.replace("    type(simpl_mesh), pointer :: smesh\n\n","    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: mbox__\n\n",1)
s=s.replace("call plist%set ('mesh', any_mesh(smesh))","mbox__%mesh => smesh\n          call plist%set ('mesh', mbox__)")
s=s.replace("call plist%set ('mesh', any_mesh(umesh))","mbox__%mesh => umesh\n          call plist%set ('mesh', mbox__)")
if "any_mesh())" in s:
    s=re.sub(r"(subroutine read_truchas_mesh_namelists \(lun\)(?:.|\n)*?type\(parameter_list\), pointer :: plist\n)", r"\1    type(any_mesh) :: ebox__\n", s, count=1)
    s=s.replace("call plist%set ('mesh', any_mesh())","call plist%set ('mesh', ebox__)")
if s!=o: open(p,'w').write(s)
PY
fi
mkdir -p "$CSRC/config"
cat > "$CSRC/config/linux-gcc.cmake" <<CFG
set(CMAKE_BUILD_TYPE Release CACHE STRING "")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "")
set(CMAKE_MAKE_PROGRAM "$FAKE/bin/ninja" CACHE FILEPATH "")
set(CMAKE_POLICY_VERSION_MINIMUM 3.5 CACHE STRING "")
set(PYTHON_LIBRARY "$PYLIB" CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR "$FAKE/inc" CACHE PATH "")
set(NUMPY_INCLUDE_DIRS "$NPINC" CACHE PATH "")
set(NUMPY_VERSION "1.0" CACHE STRING "")
set(SWIG_EXECUTABLE "$FAKE/bin/swig" CACHE FILEPATH "")
set(SWIG_DIR "$FAKE/swig" CACHE PATH "")
set(HDF5_C_COMPILER_EXECUTABLE "/nonexistent" CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE "/opt/truchas-tpl/lib/libtruchas-hdf5.so" CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE "/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so" CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR "/opt/truchas-tpl/include" CACHE PATH "")
set(HDF5_C_HL_INCLUDE_DIR "/opt/truchas-tpl/include" CACHE PATH "")
set(EXODUS_INCLUDE_DIR "$FAKE/exo" CACHE PATH "")
set(EXODUS_LIBRARY "/opt/truchas-tpl/lib/libexodus.so" CACHE FILEPATH "")
CFG

export TRUCHAS_SOURCE_DIR="$CSRC" TRUCHAS_BUILD_DIR="$CBLD" TRUCHAS_INSTALL_DIR="$WORK/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; echo "configure failed (log: $WORK/configure.log)" >&2; exit 1; }
{ /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$WORK/build0.log" 2>&1 || true; /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1 || /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1; } || { grep -A15 '^FAILED' "$WORK/build.log" | head -80 >&2; echo "build failed (log: $WORK/build.log)" >&2; exit 1; }
EXE=$(ls "$CBLD"/src/truchas/t-* 2>/dev/null | head -1)
[ -x "$EXE" ] || { echo "truchas executable not found" >&2; exit 1; }
echo "$EXE"
CBEOF
chmod +x "$DEST/build-truchas-compat.sh"
ln -sf "$DEST/build-truchas-compat.sh" /usr/local/bin/build-truchas-compat.sh 2>/dev/null || true
echo "installed $DEST/build-truchas-compat.sh"
