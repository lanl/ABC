#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

PY=python3
PYSRC="$SRC/src/python"
[[ -d $PYSRC/truchas && -d $PYSRC/fortran_write && -d $PYSRC/grid_mapping ]] || fail "python sources missing"

FC=$(command -v gfortran-11 || command -v gfortran || true)
CC=$(command -v gcc-11 || command -v gcc || true)
[[ -n $FC && -n $CC ]] || fail "compilers not found"

# ---------------------------------------------------------------- stage package
PKG="$SCRATCH/pkg"
BLD="$SCRATCH/build"
mkdir -p "$PKG/truchas" "$BLD/src/python/fortran_write" "$BLD/src/python/grid_mapping"
cp "$PYSRC"/truchas/*.py "$PKG/truchas/" || fail "copy truchas"
cp -r "$PYSRC/fortran_write" "$PKG/fortran_write"
cp -r "$PYSRC/grid_mapping" "$PKG/grid_mapping"
rm -f "$PKG/truchas/TruchasConfigBuild.py" "$PKG/truchas/TruchasConfigInstall.py"
for f in "$PYSRC"/truchas/*.py.in; do
  out="$PKG/truchas/$(basename "${f%.in}")"
  sed -e "s|@Truchas_BINARY_DIR@|$BLD|g" \
      -e "s|@Truchas_SOURCE_DIR@|$SRC|g" \
      -e "s|@CMAKE_SHARED_LIBRARY_SUFFIX@|.so|g" \
      -e "s|@PYTHON_EXECUTABLE@|$(command -v $PY)|g" \
      -e "s|@TruchasPython_INSTALL_PREFIX@|$SCRATCH/nonexistent-prefix|g" \
      -e "s|@Truchas_LIBRARY_INSTALL_DIR@|$SCRATCH/nonexistent-lib|g" \
      -e "s|@Truchas_BIN_INSTALL_DIR@|$SCRATCH/nonexistent-bin|g" \
      -e "s|@[A-Za-z_]*@|unused|g" "$f" > "$out"
done
LIBFW="$BLD/src/python/fortran_write/libfwrite.so"
LIBGM="$BLD/src/python/grid_mapping/libgridmap.so"
export PYTHONPATH="$PKG"
export PYTHONDONTWRITEBYTECODE=1
cd "$SCRATCH"

# ------------------------------------------- 1. import without compiled libraries
cat > "$SCRATCH/t1.py" <<'EOF'
import sys, os
import truchas
assert not os.path.exists(truchas.TruchasConfig.libfwrite)
assert not os.path.exists(truchas.TruchasConfig.libgridmap)
import fortran_write, grid_mapping
import truchas.TruchasData, truchas.TruchasMappedData, truchas.TruchasEnvironment
for name in ("FortranWrite",):
    assert hasattr(fortran_write, name), name
for name in ("mapper_init", "map_field", "mapper_finalize", "MapData"):
    assert hasattr(grid_mapping, name), name
print("IMPORT_OK")
EOF
out=$($PY "$SCRATCH/t1.py" 2>&1); echo "$out"
grep -q IMPORT_OK <<<"$out" || fail "importing the truchas package without compiled libraries failed"

# ---------------------------------- 2. first use without libraries must raise
cat > "$SCRATCH/t2.py" <<'EOF'
import sys, os, numpy as np
import fortran_write, grid_mapping
ok = True
try:
    fortran_write.FortranWrite(os.path.join(os.getcwd(), "x.bin"))
    print("FortranWrite did not raise"); ok = False
except Exception as e:
    print("fwrite raised", type(e).__name__)
try:
    grid_mapping.mapper_init(1, 1, np.ones((1,8), dtype=np.int32), np.ones(1, dtype=np.int32),
                             np.zeros((1,3)), "none.exo", 1.0, False)
    print("mapper_init did not raise"); ok = False
except Exception as e:
    print("gridmap raised", type(e).__name__)
print("RAISE_OK" if ok else "RAISE_BAD")
EOF
out=$($PY "$SCRATCH/t2.py" 2>&1); echo "$out"
grep -q RAISE_OK <<<"$out" || fail "first use without libraries did not raise"

# ---------------------------------------------- 3. build real libfwrite and stub libgridmap
"$FC" -fPIC -shared -o "$LIBFW" "$PYSRC/fortran_write/fortran_write.f90" -J "$SCRATCH" || fail "cannot compile fortran_write.f90"
cat > "$SCRATCH/gm.c" <<'EOF'
#include <stdlib.h>
#include <stdbool.h>
typedef struct { int ncell; int nnode; double *coord; int *connect; int *blockid; void *mapper; } map_data;
static double g_scale; static int g_portage = -1; static int g_finalized = 0;
static double coord[2*3]; static int connect[3*8]; static int blockid[3];
map_data mapper_init(int nnode, int ncell, int *cnode, int *bid, double *xyz,
                     const char *fname, double scale, bool use_portage) {
  map_data m;
  g_scale = scale; g_portage = use_portage ? 1 : 0;
  for (int i = 0; i < 6; i++) coord[i] = scale * (i + 1) + xyz[0] + xyz[3*nnode-1];
  for (int i = 0; i < 24; i++) connect[i] = i + cnode[0] + cnode[8*ncell-1];
  for (int i = 0; i < 3; i++) blockid[i] = 10 * (i + 1) + bid[ncell-1];
  m.ncell = 3; m.nnode = 2; m.coord = coord; m.connect = connect; m.blockid = blockid;
  m.mapper = (void *)0x1234;
  return m;
}
void map_field(void *mapper, int map_type, int src_size, int dest_size, double defval,
               double *src, double *dest) {
  double s = 0.0;
  for (int i = 0; i < src_size; i++) s += src[i];
  for (int i = 0; i < dest_size; i++)
    dest[i] = (mapper == (void *)0x1234 ? 1.0 : -1000.0) * (s * (i + 1) + 0.25 * map_type + defval);
}
void mapper_finalize(void *mapper) { if (mapper == (void *)0x1234) g_finalized++; }
double gm_last_scale(void) { return g_scale; }
int gm_last_portage(void) { return g_portage; }
int gm_finalized(void) { return g_finalized; }
EOF
"$CC" -fPIC -shared -o "$LIBGM" "$SCRATCH/gm.c" || fail "cannot compile gridmap stub"

cat > "$SCRATCH/t3.py" <<'EOF'
import os, struct, ctypes, numpy as np
import fortran_write
fn = os.path.join(os.getcwd(), "out.bin")
fw = fortran_write.FortranWrite(fn)
fw.write_str("TRF-3   ")
fw.write_i4x0(42)
fw.write_r8x0(1.5)
fw.write_i4x1(np.array([3, 1, 4, 1, 5]))
fw.write_r8x1(np.array([0.5, -2.25, 1e10]))
fw.write_i8x2(np.array([[1, 2], [3, -4]], dtype=np.int8))
fw.close()
fw2 = fortran_write.FortranWrite(fn + "2")
fw2.write_r8x0(-7.0)
fw2.close()

def records(path):
    data = open(path, "rb").read(); recs = []; i = 0
    while i < len(data):
        n = struct.unpack_from("<i", data, i)[0]
        recs.append(data[i+4:i+4+n])
        assert struct.unpack_from("<i", data, i+4+n)[0] == n
        i += 8 + n
    return recs
r = records(fn)
assert len(r) == 6, len(r)
assert r[0] == b"TRF-3   ", r[0]
assert struct.unpack("<i", r[1])[0] == 42
assert struct.unpack("<d", r[2])[0] == 1.5
assert list(struct.unpack("<5i", r[3])) == [3, 1, 4, 1, 5]
assert list(struct.unpack("<3d", r[4])) == [0.5, -2.25, 1e10]
assert list(struct.unpack("<4b", r[5])) == [1, 2, 3, -4]
r2 = records(fn + "2")
assert len(r2) == 1 and struct.unpack("<d", r2[0])[0] == -7.0
print("FWRITE_OK")

import truchas, grid_mapping
cnode = np.arange(1, 17).reshape(2, 8)
bid = np.array([1, 2])
xyz = np.arange(9, dtype=float).reshape(3, 3)
md = grid_mapping.mapper_init(3, 2, cnode, bid, xyz, "dest.exo", 2.5, True)
assert md.ncell == 3 and md.nnode == 2, (md.ncell, md.nnode)
assert np.allclose(np.asarray(md.node_coordinates).reshape(-1), [2.5*(i+1) + 0.0 + 8.0 for i in range(6)])
assert np.asarray(md.node_coordinates).shape == (2, 3)
assert np.asarray(md.cnode).shape == (3, 8)
assert list(np.asarray(md.cnode).reshape(-1)) == [i + 1 + 16 for i in range(24)]
assert list(np.asarray(md.blockid)) == [12, 22, 32]
lib = ctypes.CDLL(truchas.TruchasConfig.libgridmap)
lib.gm_last_scale.restype = ctypes.c_double
assert lib.gm_last_scale() == 2.5, lib.gm_last_scale()
assert lib.gm_last_portage() == 1
dest = grid_mapping.map_field(np.array([1.0, 2.0, 3.5]), md.mapper, 3)
assert np.allclose(dest, [6.5*(i+1) + 0.25 for i in range(3)]), dest
md2 = grid_mapping.mapper_init(3, 2, cnode, bid, xyz, "dest.exo", 0.5, False)
assert lib.gm_last_scale() == 0.5 and lib.gm_last_portage() == 0
grid_mapping.mapper_finalize(md.mapper)
grid_mapping.mapper_finalize(md2.mapper)
assert lib.gm_finalized() == 2, lib.gm_finalized()
print("GRIDMAP_OK")
EOF
out=$($PY "$SCRATCH/t3.py" 2>&1); echo "$out"
grep -q FWRITE_OK <<<"$out" || fail "fortran_write functional check failed"
grep -q GRIDMAP_OK <<<"$out" || fail "grid_mapping functional check failed"

# ----------------------------------- 4. reference-manual target dependencies
DOC="$SRC/doc/reference-manual/CMakeLists.txt"
[[ -f $DOC ]] || fail "doc/reference-manual/CMakeLists.txt missing"
H="$SCRATCH/cmk"; mkdir -p "$H"
cat > "$H/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.16)
project(DocHarness NONE)
set(SPHINX_FOUND TRUE)
set(SPHINX_EXECUTABLE /bin/true)
set(TruchasPython_BINARY_DIR "$SCRATCH/pkg")
foreach(t TruchasPython FortranWritePython GridMappingPython gridmap fwrite truchas truchas_exe)
  add_custom_target(\${t})
endforeach()
add_subdirectory("$SRC/doc/reference-manual" refman)
EOF
cmake -S "$H" -B "$H/b" -G Ninja >"$H/log" 2>&1 || { cat "$H/log"; fail "doc CMake harness failed to configure"; }
q=$(ninja -C "$H/b" -t query refman/reference-manual 2>&1) || { echo "$q"; fail "reference-manual target not found"; }
echo "$q"
deps=$(awk '/^  input:/{f=1;next} /^  outputs:/{f=0} f{print $1}' <<<"$q")
grep -qx "TruchasPython" <<<"$deps" || fail "reference-manual no longer depends on TruchasPython"
if grep -qx -e "gridmap" -e "fwrite" <<<"$deps"; then fail "reference-manual still depends on gridmap/fwrite"; fi

echo PASS
