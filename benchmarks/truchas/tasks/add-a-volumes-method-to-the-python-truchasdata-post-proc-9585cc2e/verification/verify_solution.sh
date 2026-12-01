#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

PYDIR="$SRC/src/python/truchas"
if [ ! -f "$PYDIR/TruchasData.py" ]; then
  echo "TruchasData.py not found"
  echo FAIL
  exit 1
fi

mkdir -p "$SCRATCH/pkg/truchas"
cp "$PYDIR"/*.py "$SCRATCH/pkg/truchas/"
: > "$SCRATCH/pkg/truchas/__init__.py"

cat > "$SCRATCH/check.py" <<'PYEOF'
import sys, os, types
import numpy as np
import h5py

src, scratch = sys.argv[1], sys.argv[2]
sys.modules['fortran_write'] = types.ModuleType('fortran_write')
sys.path.insert(0, os.path.join(scratch, 'pkg'))
sys.path.append(os.path.join(src, 'src', 'python', 'truchas'))
from truchas.TruchasData import TruchasData

failures = []

def tet(x):
    return np.dot(x[1]-x[0], np.cross(x[2]-x[0], x[3]-x[0])) / 6.0

def ref_volume(x):
    n = x.shape[0]
    if n == 4:
        return tet(x)
    if n == 5:
        return 0.5*(tet(x[[0,1,3,4]]) + tet(x[[1,2,0,4]]) + tet(x[[2,3,1,4]]) + tet(x[[3,0,2,4]]))
    if n == 6:
        return 0.5*(tet(x[[0,1,2,3]]) + tet(x[[4,3,5,1]]) + tet(x[[1,2,3,5]])
                    + tet(x[[1,2,0,4]]) + tet(x[[3,5,4,0]]) + tet(x[[0,2,5,4]]))
    c = [tet(x[[0,1,3,4]]), tet(x[[1,2,0,5]]), tet(x[[2,3,1,6]]), tet(x[[3,0,2,7]]),
         tet(x[[4,7,5,0]]), tet(x[[5,4,6,1]]), tet(x[[6,5,7,2]]), tet(x[[7,6,4,3]])]
    return 0.5*(sum(c) + tet(x[[0,2,7,5]]) + tet(x[[1,3,4,6]]))

def collapse(cn):
    if cn[0] == cn[1]: return cn[1:5]
    if cn[4] == cn[5]: return cn[:5]
    if cn[4] == cn[7]: return cn[:6]
    return cn

def raw_reference(path):
    """Reference volumes/centroids in TruchasData's (cellmap-reordered) cell order."""
    with h5py.File(path, 'r') as r:
        cm = r["Simulations/MAIN/Non-series Data/CELLMAP"][:] - 1
        nm = r["Simulations/MAIN/Non-series Data/NODEMAP"][:] - 1
        conn = r["Meshes/DEFAULT/Element Connectivity"][:] - 1
        xyz = r["Meshes/DEFAULT/Nodal Coordinates"][:]
    cinv = np.empty(cm.size, cm.dtype); cinv[cm] = np.arange(cm.size)
    vol = np.empty(cm.size); cen = np.empty((cm.size, 3))
    for k in range(cm.size):
        cn = collapse(conn[cinv[k]])
        x = xyz[cn]
        vol[k] = ref_volume(x)
        cen[k] = x.mean(axis=0)
    return vol, cen

def check_file(path, label, expect_total=None, expect_each=None):
    try:
        d = TruchasData(path)
        v = d.volumes()
        v = np.asarray(v, dtype=float).reshape(-1)
    except Exception as e:
        failures.append("%s: volumes() raised %r" % (label, e)); return
    rv, rc = raw_reference(path)
    if v.shape != rv.shape:
        failures.append("%s: wrong shape %s, expected %s" % (label, v.shape, rv.shape)); return
    scale = np.max(np.abs(rv))
    err = np.max(np.abs(v - rv)) / scale
    if not err < 1e-9:
        bad = int(np.argmax(np.abs(v - rv)))
        failures.append("%s: max rel volume error %.3e (cell %d: got %r expected %r)" % (label, err, bad, v[bad], rv[bad]))
    if expect_total is not None and not abs(v.sum() - expect_total) <= 1e-9*abs(expect_total):
        failures.append("%s: total volume %r expected %r" % (label, v.sum(), expect_total))
    if expect_each is not None and not np.all(np.abs(v - expect_each) <= 1e-9*abs(expect_each)):
        failures.append("%s: cell volumes not all %r" % (label, expect_each))
    # repeat call must give same result (cached or recomputed)
    try:
        v2 = np.asarray(d.volumes(), dtype=float).reshape(-1)
        if not np.array_equal(v, v2):
            failures.append("%s: second volumes() call differs" % label)
    except Exception as e:
        failures.append("%s: second volumes() call raised %r" % (label, e))
    # centroids must still work and be the vertex average of the distinct nodes
    try:
        c = np.asarray(TruchasData(path).centroids(), dtype=float).reshape(-1, 3)
        if c.shape != rc.shape or not np.allclose(c, rc, rtol=1e-10, atol=1e-12*np.max(np.abs(rc))):
            failures.append("%s: centroids() changed/incorrect" % label)
    except Exception as e:
        failures.append("%s: centroids() raised %r" % (label, e))

T = os.path.join(src, 'test')
check_file(os.path.join(T, 'advection/advection-2b_golden/advection-2b.h5'), 'hex mesh', expect_total=961.0, expect_each=1.0)
check_file(os.path.join(T, 'vfrad1-tet/vfrad1-tet_golden/vfrad1-tet.h5'), 'tet mesh')
check_file(os.path.join(T, 'ustruc1/ustruc1_golden/ustruc1.h5'), 'hex/wedge mesh')
check_file(os.path.join(T, 'advection/advection-3b-exact_pgolden/advection-3b-exact.h5'), 'mixed mesh')

# Synthetic file: warped cells of each type, shuffled CELLMAP/NODEMAP.
rng = np.random.RandomState(12345)
cube = np.array([[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0,0,1],[1,0,1],[1,1,1],[0,1,1]], float)
pyr = np.array([[0,0,0],[2,0,0],[2,1.5,0],[0,1.5,0],[0.9,0.7,1.3]], float)
wed = np.array([[0,0,0],[1.5,0,0],[0.3,1.2,0],[0,0,2],[1.5,0,2],[0.3,1.2,2]], float)
tt = np.array([[0,0,0],[1,0,0],[0,1,0],[0,0,1]], float)
cells = []; coords = []
def add(x, pattern):
    base = sum(len(c) for c in coords)
    coords.append(x)
    cells.append([base + p for p in pattern])
for i in range(6):
    s = 0.5 + rng.rand(3); off = 3*rng.rand(3)
    add(cube*s + off + 0.25*(rng.rand(8,3)-0.5), [0,1,2,3,4,5,6,7])
    add(pyr*s + off + 0.25*(rng.rand(5,3)-0.5), [0,1,2,3,4,4,4,4])
    add(wed*s + off + 0.25*(rng.rand(6,3)-0.5), [0,1,2,3,4,5,5,4])
    add(tt*s + off + 0.15*(rng.rand(4,3)-0.5), [0,0,1,2,3,3,3,3])
xyz = np.vstack(coords); conn = np.array(cells)
nn, nc = xyz.shape[0], conn.shape[0]
nperm = rng.permutation(nn); cperm = rng.permutation(nc)
# file node j holds original node nperm[j]; file cell i holds original cell cperm[i]
ninv = np.empty(nn, int); ninv[nperm] = np.arange(nn)
fconn = ninv[conn[cperm]] + 1
fxyz = xyz[nperm]
syn = os.path.join(scratch, 'synthetic.h5')
with h5py.File(syn, 'w') as f:
    f["Meshes/DEFAULT/Element Connectivity"] = fconn.astype(np.int32)
    f["Meshes/DEFAULT/Nodal Coordinates"] = fxyz
    f["Simulations/MAIN/Non-series Data/CELLMAP"] = (cperm + 1).astype(np.int32)
    f["Simulations/MAIN/Non-series Data/NODEMAP"] = (nperm + 1).astype(np.int32)
check_file(syn, 'synthetic warped mesh')
# independent check against the unshuffled original ordering
try:
    v = np.asarray(TruchasData(syn).volumes(), float).reshape(-1)
    direct = np.array([ref_volume(xyz[collapse(np.array(c))]) for c in cells])
    if not np.allclose(v, direct, rtol=1e-9, atol=0):
        failures.append("synthetic: volumes not in Truchas cell order")
except Exception as e:
    failures.append("synthetic direct: %r" % (e,))

if failures:
    for f in failures: print("  -", f)
    sys.exit(1)
print("all volume checks passed")
PYEOF

if python3 "$SCRATCH/check.py" "$SRC" "$SCRATCH"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
