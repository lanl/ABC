#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

SCRIPT_IN="$SRC/src/python/bin/write-xdmf.py.in"
if [ ! -f "$SCRIPT_IN" ]; then
  echo "missing $SCRIPT_IN"
  echo FAIL
  exit 1
fi

# The script template has no @VAR@ substitutions that matter; copy it as-is.
mkdir -p "$SCRATCH/bin" "$SCRATCH/stub" "$SCRATCH/data"
cp "$SCRIPT_IN" "$SCRATCH/bin/write-xdmf.py"

# Provide a minimal scipy shim (old scipy re-exported numpy) only if scipy is absent.
if ! python3 -c "import scipy" >/dev/null 2>&1; then
  cat > "$SCRATCH/stub/scipy.py" <<'PY'
from numpy import *
import numpy as _np
ndarray = _np.ndarray
PY
  export PYTHONPATH="$SCRATCH/stub${PYTHONPATH:+:$PYTHONPATH}"
fi

cat > "$SCRATCH/check.py" <<'PY'
import sys, os, subprocess, posixpath
import numpy as np
import h5py
from xml.etree import ElementTree as ET

scratch, script = sys.argv[1], sys.argv[2]
h5file = os.path.join(scratch, "data", "case.h5")

def S(s):
    return np.bytes_(s.encode())

with h5py.File(h5file, "w") as f:
    mesh = f.create_group("/Simulations/MAIN/Mesh")
    mesh.create_dataset("Nodal Coordinates", data=np.zeros((8, 3), dtype="float64"))
    conn = mesh.create_dataset("Element Connectivity", data=np.arange(8, dtype="int32").reshape(1, 8))
    conn.attrs["Offset"] = np.int32(1)
    sd = f.create_group("/Simulations/MAIN/Series Data")
    for k, t in ((1, 0.0), (2, 0.5)):
        s = sd.create_group("Series %d" % k)
        s.attrs["time"] = np.float64(t)
        d = s.create_dataset("Z_TEMP", data=np.zeros(1))
        d.attrs["FIELDNAME"] = S("Temperature")
        d.attrs["FIELDTYPE"] = S("CELL")
        d = s.create_dataset("Z_ENTHALPY", data=np.zeros(1))
        d.attrs["FIELDNAME"] = np.array([b"Enthalpy"], dtype="S8")
        d.attrs["FIELDTYPE"] = S("CELL")
        d = s.create_dataset("Z_RHO", data=np.zeros(1))
        d.attrs["FIELDTYPE"] = S("CELL")
        d = s.create_dataset("Z_NODEPHI", data=np.zeros(8))
        d.attrs["FIELDNAME"] = np.array([b"NodePotential"], dtype="S13")
        d.attrs["FIELDTYPE"] = S("NODE")
        d = s.create_dataset("Z_SKIPME", data=np.zeros(1))
        d.attrs["FIELDNAME"] = S("ShouldNotAppear")
        d = s.create_dataset("Z_VC", data=np.zeros((1, 3)))
        d.attrs["FIELDTYPE"] = S("CELL")
        d = s.create_dataset("VOF", data=np.zeros((1, 2)))
        d.attrs["FIELDTYPE"] = S("CELL")
        d.attrs["FIELDNAME1"] = S("vof1")
        d.attrs["FIELDNAME2"] = S("vof2")

r = subprocess.run([sys.executable, script, h5file], cwd=os.path.join(scratch, "data"),
                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
print(r.stdout)
if r.returncode != 0:
    print("write-xdmf.py exited with status", r.returncode)
    sys.exit(1)

xmf = os.path.splitext(h5file)[0] + ".xmf"
if not os.path.isfile(xmf):
    print("no .xmf output produced"); sys.exit(1)
text = open(xmf, "rb").read().decode()
start = text.find("<Xdmf")
root = ET.fromstring(text[start:])

ok = True
def fail(msg):
    global ok
    ok = False
    print("CHECK FAILED:", msg)

grids = [g for g in root.iter("Grid") if g.find("Time") is not None]
if len(grids) != 2:
    fail("expected 2 time grids, got %d" % len(grids))

expected = {
    "Temperature": ("Scalar", "Cell", "Z_TEMP", "1"),
    "Enthalpy": ("Scalar", "Cell", "Z_ENTHALPY", "1"),
    "Z_RHO": ("Scalar", "Cell", "Z_RHO", "1"),
    "NodePotential": ("Scalar", "Node", "Z_NODEPHI", "8"),
    "Z_VC": ("Vector", "Cell", "Z_VC", "1 3"),
}
for g in grids:
    attrs = {}
    for a in g.findall("Attribute"):
        attrs.setdefault(a.get("Name"), []).append(a)
    names = sorted(attrs)
    want = sorted(list(expected) + ["vof1", "vof2"])
    if names != want:
        fail("attribute names %r != expected %r" % (names, want))
    for name, (atype, center, dsname, dims) in expected.items():
        if name not in attrs: continue
        if len(attrs[name]) != 1:
            fail("attribute %s appears %d times" % (name, len(attrs[name]))); continue
        a = attrs[name][0]
        if a.get("AttributeType") != atype: fail("%s AttributeType %r" % (name, a.get("AttributeType")))
        if a.get("Center") != center: fail("%s Center %r" % (name, a.get("Center")))
        di = a.find("DataItem")
        if di is None: fail("%s has no DataItem" % name); continue
        if di.get("Name") != name: fail("%s DataItem Name %r" % (name, di.get("Name")))
        if di.get("Dimensions") != dims: fail("%s DataItem Dimensions %r" % (name, di.get("Dimensions")))
        if di.get("Format") != "HDF": fail("%s DataItem Format %r" % (name, di.get("Format")))
        txt = (di.text or "").strip()
        if not txt.endswith("/" + dsname):
            fail("%s DataItem path %r" % (name, txt))
    for n, vn in enumerate(("vof1", "vof2")):
        if vn not in attrs: continue
        a = attrs[vn][0]
        if a.get("AttributeType") != "Scalar" or a.get("Center") != "Cell":
            fail("%s attribute type/center wrong" % vn)
        hs = a.find("DataItem")
        if hs is None or hs.get("ItemType") != "HyperSlab":
            fail("%s not a hyperslab" % vn)

if not ok:
    sys.exit(1)
print("all checks passed")
PY

if python3 "$SCRATCH/check.py" "$SCRATCH" "$SCRATCH/bin/write-xdmf.py"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
