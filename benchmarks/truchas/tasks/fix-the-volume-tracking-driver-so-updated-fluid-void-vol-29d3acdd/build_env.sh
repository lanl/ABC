#!/bin/bash
# Environment setup: the image's TPL stack is newer than this 2018 Truchas tree,
# so the stock configure/build scripts cannot build it directly. Install a
# helper that copies a source tree into a scratch directory, applies
# toolchain-compatibility shims (HDF5/Exodus/petaca/hypre/python detection and
# API drift; nothing related to volume tracking), and builds the truchas
# executable.
set -euo pipefail
DEST=/opt/truchas-tools/legacy-build.sh
if ! { mkdir -p /opt/truchas-tools 2>/dev/null && touch "$DEST" 2>/dev/null; }; then
  DEST="${HOME:-/tmp}/bin/legacy-build.sh"; mkdir -p "$(dirname "$DEST")"
fi
cat > "$DEST" <<'EOLB'
#!/bin/bash
# Usage: legacy_build.sh <truchas-src-tree> <workdir>
# Copies the tree into <workdir>/src, applies toolchain-compatibility fixes
# (none touching volume tracking), builds a compatible petaca, configures and
# builds the truchas executable. Prints path of executable on last line.
set -euo pipefail
ORIG="$1"; W="$2"
mkdir -p "$W"
rm -rf "$W/src"
mkdir -p "$W/src"
tar -C "$ORIG" --exclude=.git -cf - . | tar -C "$W/src" -xf -
S="$W/src"
C="$W/compat"; mkdir -p "$C"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$C/libhdf5.so"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$C/libhdf5_hl.so"
cat > "$C/h5pcc" <<EOT
#!/bin/sh
if [ "\$1" = "-showconfig" ]; then echo "Parallel HDF5: yes"; echo "HDF5 Version: 1.14.4.2"; exit 0; fi
if [ "\$1" = "-show" ]; then echo "mpicc -I/opt/truchas-tpl/include -L$C -lhdf5_hl -lhdf5"; exit 0; fi
exec mpicc -I/opt/truchas-tpl/include "\$@" -L$C -Wl,-rpath,/opt/truchas-tpl/lib -lhdf5_hl -lhdf5
EOT
chmod +x "$C/h5pcc"

# petaca with legacy argument order for parameter_list%get (default before stat/errmsg)
P="$W/petaca"
if [ ! -f "$P/inst/lib/libpetaca.so" ]; then
  rm -rf "$P"; mkdir -p "$P"
  cp -r /opt/build/truchas-tpl/petaca/src/petaca "$P/src"
  sed -i 's/stat, errmsg, default)/default, stat, errmsg)/' "$P/src/src/parameter_list_type.F90"
  sed -i 's/\$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>//' "$P/src/CMakeLists.txt"
  cmake -S "$P/src" -B "$P/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
    -DYAJL_INCLUDE_DIR=/opt/truchas-tpl/include -DYAJL_LIBRARY=/opt/truchas-tpl/lib/libyajl.so \
    -DCMAKE_INSTALL_PREFIX="$P/inst" -DBUILD_SHARED_LIBS=ON >/dev/null
  ninja -C "$P/build" install >/dev/null
fi

cat > "$S/config/linux-gcc.cmake" <<EOT
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "")
set(PYTHON_LIBRARIES /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE STRING "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/lib/python3/dist-packages/numpy/core/include CACHE STRING "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(HDF5_C_COMPILER_EXECUTABLE $C/h5pcc CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(PETACA_LIBRARY $P/inst/lib/libpetaca.so CACHE FILEPATH "")
EOT

python3 - "$S" <<'EOPY'
import sys, re, os
S = sys.argv[1]
def edit(rel, pairs, required=True):
    p = os.path.join(S, rel)
    s = open(p).read()
    for a, b in pairs:
        if a in s:
            s = s.replace(a, b)
    open(p, 'w').write(s)
edit('cmake/Modules/FindExodus.cmake', [
    ('find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)'),
    ('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')])
edit('cmake/Modules/FindNumPy.cmake', [
    ('print numpy.get_include()', 'print(numpy.get_include())'),
    ('print numpy.__version__', 'print(numpy.__version__)')])
edit('CMakeLists.txt', [
    ('if(NOT SWIG_FOUND)\n  message(FATAL_ERROR "Could NOT find a suitable swig executable")',
     'if(FALSE)\n  message(FATAL_ERROR "Could NOT find a suitable swig executable")'),
    ('\nadd_subdirectory(test)', '\n#add_subdirectory(test)')])
edit('src/CMakeLists.txt', [
    ('\nadd_subdirectory(tools)', '\n#add_subdirectory(tools)'),
    ('\nadd_subdirectory(python)', '\n#add_subdirectory(python)')])
edit('src/packages/danu/CMakeLists.txt', [('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)')])
# danu: herr_t/hid_t mismatches with its own headers under 64-bit hid_t
p = os.path.join(S, 'src/packages/danu/src/link.c'); s = open(p).read()
s = re.sub(r'^hid_t danu_link_create_', 'herr_t danu_link_create_', s, flags=re.M); open(p,'w').write(s)
p = os.path.join(S, 'src/packages/danu/src/dataset.c'); s = open(p).read()
s = re.sub(r'^(\s*)hid_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(', r'\1herr_t \2(', s, flags=re.M); open(p,'w').write(s)
p = os.path.join(S, 'src/packages/danu/src/mesh.c'); s = open(p).read()
s = re.sub(r'^hid_t mesh_create_coordinates\(', 'herr_t mesh_create_coordinates(', s, flags=re.M)
s = re.sub(r'^herr_t mesh_create_connectivity\(', 'hid_t mesh_create_connectivity(', s, flags=re.M); open(p,'w').write(s)
# gfortran-11 ICE on any_mesh structure constructors
p = os.path.join(S, 'src/truchas/distributed_mesh/mesh_manager.F90'); s = open(p).read()
if 'type(any_mesh) :: am_compat' not in s:
    s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: am_compat\n", 1)
s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "am_compat%mesh => smesh\n          call plist%set ('mesh', am_compat)")
s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "am_compat%mesh => umesh\n          call plist%set ('mesh', am_compat)")
s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', any_mesh(null()))")
open(p,'w').write(s)
# modern hypre requires HYPRE_Initialize
p = os.path.join(S, 'src/truchas/solver/hypre_ext.c'); s = open(p).read()
if 'HYPRE_Initialized()' not in s:
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
open(p,'w').write(s)
EOPY

B="$W/build"
export TRUCHAS_SOURCE_DIR="$S" TRUCHAS_BUILD_DIR="$B" TRUCHAS_INSTALL_DIR="$W/install"
/opt/truchas-tools/configure-truchas.sh Release > "$W/configure.log" 2>&1
ok=0
for i in 1 2 3 4 5 6; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe -- -k 0 > "$W/build.log" 2>&1; then ok=1; break; fi
done
[ $ok = 1 ] || { tail -40 "$W/build.log" >&2; exit 1; }
ls "$B"/src/truchas/t-* | head -1
EOLB
chmod +x "$DEST"
echo "installed $DEST"
