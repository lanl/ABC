#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/python" && ! -d "$SRC/src/python" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

PY="$SRC/src/python"
[[ -f "$PY/bin/write-gmv.py.in" ]] || fail "write-gmv.py.in not found"
[[ -d "$PY/truchas" ]] || fail "python truchas package not found"

PKG="$SCRATCH/pylib"
mkdir -p "$PKG/truchas" "$PKG/fortran_write" "$PKG/grid_mapping" "$SCRATCH/bin"
configure() { sed -e 's/@[A-Za-z0-9_]*@/\/nonexistent/g' "$1" > "$2"; }
for f in "$PY"/truchas/*; do
  b="$(basename "$f")"
  case "$b" in
    *.in) configure "$f" "$PKG/truchas/${b%.in}" ;;
    *.py) cp "$f" "$PKG/truchas/$b" ;;
  esac
done
printf 'class FortranWrite:\n    pass\n' > "$PKG/fortran_write/__init__.py"
printf 'pass\n' > "$PKG/grid_mapping/__init__.py"
configure "$PY/bin/write-gmv.py.in" "$SCRATCH/bin/write-gmv.py"

cat > "$SCRATCH/check.py" <<'PYEOF'
import os, sys, struct, subprocess, shutil
import numpy as np
import h5py

src, scratch = sys.argv[1], sys.argv[2]
pkg = os.path.join(scratch, "pylib")
script = os.path.join(scratch, "bin", "write-gmv.py")
env = dict(os.environ, PYTHONPATH=pkg)

cases = ["test/ds1/ds1_golden/ds1.h5",
         "test/ustruc1/ustruc1_golden/ustruc1.h5",
         "test/vfrad1-tet/vfrad1-tet_golden/vfrad1-tet.h5"]

def expected(h5file):
    f = h5py.File(h5file, "r")
    conn = f["Meshes/DEFAULT/Element Connectivity"][:].astype(np.int64)
    coords = f["Meshes/DEFAULT/Nodal Coordinates"][:]
    cm = f["Simulations/MAIN/Non-series Data/CELLMAP"][:].astype(np.int64) - 1
    nm = f["Simulations/MAIN/Non-series Data/NODEMAP"][:].astype(np.int64) - 1
    inv_c = np.empty_like(cm); inv_c[cm] = np.arange(cm.size)
    inv_n = np.empty_like(nm); inv_n[nm] = np.arange(nm.size)
    xyz = coords[inv_n]
    cells = []
    for cn0 in conn[inv_c]:
        cn = nm[cn0 - 1] + 1  # 1-based output numbering
        if cn[0] == cn[1]:
            cells.append(("ptet4", list(cn[1:5])))
        elif cn[4] == cn[5]:
            cells.append(("ppyrmd5", list(cn[:5])))
        elif cn[4] == cn[7]:
            cells.append(("pprism6", list(cn[[0,3,4,1,2,5]])))
        else:
            cells.append(("phex8", list(cn)))
    return xyz, cells

def parse_ascii(path):
    toks = open(path).read().split()
    i = 0
    assert toks[0] == "gmvinput" and toks[1] == "ascii", "bad header"
    i = 2
    assert toks[i] == "nodes"; n = int(toks[i+1]); i += 2
    xyz = np.array([float(t) for t in toks[i:i+3*n]]).reshape(3, n).T; i += 3*n
    assert toks[i] == "cells", "expected cells keyword"; nc = int(toks[i+1]); i += 2
    cells = []
    for _ in range(nc):
        name = toks[i]; nv = int(toks[i+1]); i += 2
        cells.append((name, [int(t) for t in toks[i:i+nv]])); i += nv
    assert toks[i] == "endgmv", "expected endgmv"
    return xyz, cells

def parse_binary(path):
    b = open(path, "rb").read()
    p = 0
    def s8():
        nonlocal p; v = b[p:p+8].decode().strip(); p += 8; return v
    def i4():
        nonlocal p; v = struct.unpack("<i", b[p:p+4])[0]; p += 4; return v
    assert s8() == "gmvinput" and s8() == "ieeei4r8", "bad binary header"
    assert s8() == "nodes"; n = i4()
    xyz = np.frombuffer(b[p:p+24*n], dtype="<f8").reshape(3, n).T; p += 24*n
    assert s8() == "cells", "expected cells"; nc = i4()
    cells = []
    for _ in range(nc):
        name = s8(); nv = i4()
        cells.append((name, list(np.frombuffer(b[p:p+4*nv], dtype="<i4")))); p += 4*nv
    assert s8() == "endgmv", "expected endgmv"
    return xyz, cells

ok = True
for case in cases:
    h5 = os.path.join(src, case)
    if not os.path.isfile(h5):
        print("missing input", case); ok = False; continue
    exyz, ecells = expected(h5)
    nnode = exyz.shape[0]
    for binary in (False, True):
        work = os.path.join(scratch, "run_%s_%d" % (os.path.basename(case), binary))
        os.makedirs(work)
        cmd = [sys.executable, script, "--base", "out", h5] + (["-b"] if binary else [])
        r = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True)
        tag = "%s (%s)" % (case, "binary" if binary else "ascii")
        if r.returncode != 0 and case == cases[0]:
            print("write-gmv failed for", tag); print(r.stdout[-2000:]); print(r.stderr[-2000:])
            ok = False; continue
        mesh = os.path.join(work, "out-mesh.gmv")
        if not os.path.isfile(mesh):
            print("no mesh file for", tag); ok = False; continue
        try:
            xyz, cells = (parse_binary if binary else parse_ascii)(mesh)
        except Exception as e:
            print("could not parse mesh file for", tag, repr(e)); ok = False; continue
        if xyz.shape != exyz.shape or not np.allclose(xyz, exyz, rtol=1e-12, atol=0):
            print("node coordinates wrong for", tag); ok = False
        if len(cells) != len(ecells):
            print("cell count wrong for", tag); ok = False; continue
        allidx = np.concatenate([np.asarray(c[1], dtype=np.int64) for c in cells])
        print("%s: node index range [%d, %d], nnode=%d" % (tag, allidx.min(), allidx.max(), nnode))
        if allidx.min() < 1 or allidx.max() > nnode:
            print("node indices out of 1..nnode range for", tag); ok = False
        bad = sum(1 for c, e in zip(cells, ecells)
                  if c[0] != e[0] or [int(v) for v in c[1]] != [int(v) for v in e[1]])
        if bad:
            print("%d cells have wrong type/connectivity for %s" % (bad, tag)); ok = False
        if case == cases[0] and not os.path.isfile(os.path.join(work, "out-data.gmv.0000")):
            print("data file missing for", tag); ok = False

# cell_node_map must remain 0-based
sys.path.insert(0, pkg)
import truchas
for case in cases:
    td = truchas.TruchasData(os.path.join(src, case))
    cn = np.asarray(td.cell_node_map())
    _, ecells = expected(os.path.join(src, case))
    if cn.min() != 0 or cn.max() != td.nnode - 1:
        print("cell_node_map() is no longer 0-based for", case); ok = False
    cn2 = np.asarray(td.cell_node_map())
    if not np.array_equal(cn, cn2):
        print("cell_node_map() not stable across calls for", case); ok = False

sys.exit(0 if ok else 1)
PYEOF

if python3 "$SCRATCH/check.py" "$SRC" "$SCRATCH"; then
  echo PASS
else
  echo FAIL
  exit 1
fi
