#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

MOD="$SRC/src/python/truchas/TruchasData.py"
if [ ! -f "$MOD" ]; then
  echo "missing $MOD"
  echo FAIL
  exit 1
fi

mkdir -p "$SCRATCH/stubs"
cat > "$SCRATCH/stubs/scipy.py" <<'PY'
import numpy as _np
from numpy import *
def __getattr__(name):
    return getattr(_np, name)
PY
cat > "$SCRATCH/stubs/fortran_write.py" <<'PY'
class FortranWrite:
    def __init__(self, *a, **k):
        raise RuntimeError("fortran_write stub")
PY

cat > "$SCRATCH/check.py" <<'PY'
import sys, importlib.util, traceback
import numpy as np
import h5py

mod_path, scratch = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("TruchasData_under_test", mod_path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
TruchasData = m.TruchasData

ncell, nnode = 7, 5
# h5 cellmap (1-based) is a permutation; class inverts it
cm = np.array([3, 1, 7, 5, 2, 6, 4])
nm = np.array([2, 1, 3, 5, 4])
inv = np.empty(ncell, int); inv[cm - 1] = np.arange(ncell)
# block ids in "external" (mapped) order desired:
bid_ext = np.array([1, 2, 1, 3, 2, 1, 2])
bid_h5 = np.empty(ncell, int); bid_h5[inv] = bid_ext
rng = np.random.RandomState(1234)
vof2_ext = rng.rand(ncell, 2)
vof3_ext = rng.rand(ncell, 3)
temp_ext = rng.rand(ncell) + 300.0
rho_ext = rng.rand(ncell) + 7000.0
def to_h5(a):
    out = np.empty_like(a); out[inv] = a; return out

fn = scratch + "/data.h5"
with h5py.File(fn, "w") as f:
    nsd = f.create_group("Simulations/MAIN/Non-series Data")
    nsd["CELLMAP"] = cm
    nsd["NODEMAP"] = nm
    nsd["BLOCKID"] = bid_h5
    s = f.create_group("Simulations/MAIN/Series Data/Series 1")
    s["VOF"] = to_h5(vof2_ext)
    s["VOF3"] = to_h5(vof3_ext)
    s["Z_TEMP"] = to_h5(temp_ext)
    s["Z_RHO"] = to_h5(rho_ext)

failures = []
def check(name, fn_):
    try:
        fn_()
        print("ok   :", name)
    except Exception:
        print("FAIL :", name)
        traceback.print_exc()
        failures.append(name)

def fresh():
    return TruchasData(fn)

def t_sanity():
    td = fresh()
    assert np.array_equal(np.asarray(td.blockid()), bid_ext)
    assert np.array_equal(np.asarray(td.field(1, "VOF")), vof2_ext)

def t_vof_list2():
    td = fresh()
    td.assign_value_block(1, "VOF", 1, [0, 1])
    v = np.asarray(td.field(1, "VOF"), dtype=float)
    assert v.shape == (ncell, 2), v.shape
    for i in range(ncell):
        if bid_ext[i] == 1:
            assert np.array_equal(v[i], [0.0, 1.0]), (i, v[i])
        else:
            assert np.array_equal(v[i], vof2_ext[i]), (i, v[i])

def t_vof_list3_float():
    td = fresh()
    val = [0.25, 0.5, 0.25]
    td.assign_value_block(1, "VOF3", 2, val)
    v = np.asarray(td.field(1, "VOF3"), dtype=float)
    assert v.shape == (ncell, 3), v.shape
    for i in range(ncell):
        exp = val if bid_ext[i] == 2 else vof3_ext[i]
        assert np.array_equal(v[i], exp), (i, v[i])

def t_vof_sequential():
    td = fresh()
    td.assign_value_block(1, "VOF", 1, [0, 1])
    td.assign_value_block(1, "VOF", 3, [1, 0])
    v = np.asarray(td.field(1, "VOF"), dtype=float)
    for i in range(ncell):
        if bid_ext[i] == 1: exp = [0.0, 1.0]
        elif bid_ext[i] == 3: exp = [1.0, 0.0]
        else: exp = vof2_ext[i]
        assert np.array_equal(v[i], exp), (i, v[i])
    # other fields untouched
    assert np.array_equal(np.asarray(td.field(1, "VOF3")), vof3_ext)
    assert np.array_equal(np.asarray(td.field(1, "Z_TEMP")), temp_ext)

def t_vof_absent_block():
    td = fresh()
    td.assign_value_block(1, "VOF", 9, [0, 1])
    v = np.asarray(td.field(1, "VOF"), dtype=float)
    assert np.array_equal(v, vof2_ext)

def t_scalar_1d():
    td = fresh()
    td.assign_value_block(1, "Z_TEMP", 1, 0)
    t = np.asarray(td.field(1, "Z_TEMP"), dtype=float)
    assert t.shape == (ncell,), t.shape
    exp = np.where(bid_ext == 1, 0.0, temp_ext)
    assert np.array_equal(t, exp), t

def t_scalar_1d_float():
    td = fresh()
    td.assign_value_block(1, "Z_TEMP", 2, 1234.5)
    t = np.asarray(td.field(1, "Z_TEMP"), dtype=float)
    exp = np.where(bid_ext == 2, 1234.5, temp_ext)
    assert np.array_equal(t, exp), t

def t_percell_1d():
    td = fresh()
    x = np.arange(ncell, dtype=float) * 10.0 + 1.0
    td.assign_value_block(1, "Z_RHO", 1, x)
    r = np.asarray(td.field(1, "Z_RHO"), dtype=float)
    exp = np.where(bid_ext == 1, x, rho_ext)
    assert np.array_equal(r, exp), r

check("sanity", t_sanity)
check("vector list value on 2-component field", t_vof_list2)
check("vector list value on 3-component field", t_vof_list3_float)
check("sequential vector assignments to different blocks", t_vof_sequential)
check("vector value, block not present", t_vof_absent_block)
check("scalar value on 1-D field (int)", t_scalar_1d)
check("scalar value on 1-D field (float)", t_scalar_1d_float)
check("per-cell array value on 1-D field", t_percell_1d)

if failures:
    print("failures:", failures)
    sys.exit(1)
PY

if PYTHONPATH="$SCRATCH/stubs" python3 "$SCRATCH/check.py" "$MOD" "$SCRATCH"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
