#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

SCRIPT="$SRC/src/python/bin/write-xdmf.py.in"
if [ ! -f "$SCRIPT" ]; then
  echo "missing $SCRIPT"
  echo FAIL
  exit 1
fi

cat > "$SCRATCH/check.py" <<'PYEOF'
import os, sys, subprocess, shutil
import numpy as np
import h5py
from xml.etree import ElementTree as ET

script = sys.argv[1]
scratch = sys.argv[2]
failures = []

def fail(msg):
    failures.append(msg)
    print("FAILED:", msg)

def make_h5(path):
    with h5py.File(path, "w") as f:
        nn, ne = 12, 2
        x = np.arange(nn * 3, dtype=np.float64).reshape(nn, 3)
        c = (np.arange(ne * 8, dtype=np.int32).reshape(ne, 8) % nn) + 1
        for mp in ("Simulations/MAIN/Mesh", "Meshes/DEFAULT"):
            f.create_dataset(mp + "/Nodal Coordinates", data=x)
            d = f.create_dataset(mp + "/Element Connectivity", data=c)
            d.attrs["Offset"] = np.int32(1)
        sd = f.create_group("Simulations/MAIN/Series Data")
        for k in (1, 2, 3):
            s = sd.create_group("Series %d" % k)
            s.attrs["time"] = np.float64(0.5 * k)
            d = s.create_dataset("Z_TEMP", data=np.full(ne, 300.0 + k))
            d.attrs["FIELDNAME"] = np.bytes_(b"T")
            d.attrs["FIELDTYPE"] = np.bytes_(b"CELL")
            d = s.create_dataset("Z_RHO", data=np.full(ne, 7.0))
            d.attrs["FIELDNAME"] = np.bytes_(b"Density")
            d.attrs["FIELDTYPE"] = np.bytes_(b"CELL")
            d = s.create_dataset("Z_VC", data=np.zeros((ne, 3)))
            d.attrs["FIELDTYPE"] = np.bytes_(b"CELL")
            d = s.create_dataset("VOF", data=np.full((ne, 2), 0.5))
            d.attrs["FIELDNAME1"] = np.bytes_(b"VOF0001")
            d.attrs["FIELDNAME2"] = np.bytes_(b"VOF0002")
            d.attrs["FIELDTYPE"] = np.bytes_(b"CELL")
            d = s.create_dataset("Displacement", data=np.zeros((nn, 3)))
            d.attrs["FIELDTYPE"] = np.bytes_(b"NODE")

def run(args, cwd):
    p = subprocess.run([sys.executable, script] + args, cwd=cwd,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       timeout=120)
    return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")

def check_xmf(xmf, h5path, label):
    base = os.path.basename(h5path)
    if not os.path.isfile(xmf):
        fail("%s: expected output %s not written" % (label, xmf))
        return
    try:
        tree = ET.parse(xmf)
    except Exception as e:
        fail("%s: output is not parseable XML: %s" % (label, e))
        return
    items = [e for e in tree.iter() if e.tag.split('}')[-1] == "DataItem"
             and e.attrib.get("Format") == "HDF"]
    # 1 coords + 1 connectivity + 3 series * 5 fields
    if len(items) < 17:
        fail("%s: expected at least 17 HDF DataItems, found %d" % (label, len(items)))
    with h5py.File(h5path, "r") as f:
        for e in items:
            t = (e.text or "").strip()
            if ":" not in t:
                fail("%s: DataItem text lacks file:path form: %r" % (label, t))
                continue
            fpart, dpart = t.split(":", 1)
            if os.path.normpath(fpart) != base:
                fail("%s: DataItem references %r, expected %r" % (label, fpart, base))
            if dpart not in f:
                fail("%s: DataItem dataset %r not in HDF5 file" % (label, dpart))
            # the reference must resolve relative to the .xmf location
            resolved = os.path.join(os.path.dirname(os.path.abspath(xmf)), fpart)
            if not (os.path.exists(resolved) and os.path.samefile(resolved, h5path)):
                fail("%s: reference %r does not resolve to the HDF5 file" % (label, fpart))

def no_traceback(label, rc, out, err):
    if "Traceback" in out or "Traceback" in err:
        fail("%s: uncaught Python traceback:\n%s" % (label, err[-2000:]))
        return False
    return True

# ---------- part 1: HDF5 in another directory ----------
data = os.path.join(scratch, "data", "sub.dir")
run_dir = os.path.join(scratch, "run")
os.makedirs(data); os.makedirs(run_dir)
h5a = os.path.join(data, "case-one.h5")
make_h5(h5a)

rc, out, err = run([os.path.relpath(h5a, run_dir)], run_dir)
if rc != 0 or not no_traceback("relative path", rc, out, err):
    fail("relative path: exit code %d\n%s" % (rc, err[-2000:]))
check_xmf(os.path.join(data, "case-one.xmf"), h5a, "relative path")
if os.path.exists(os.path.join(run_dir, "case-one.xmf")):
    fail("relative path: .xmf written in cwd instead of next to the .h5")

data2 = os.path.join(scratch, "abs", "deeper")
os.makedirs(data2)
h5b = os.path.join(data2, "run2.h5")
make_h5(h5b)
rc, out, err = run([h5b], run_dir)
if rc != 0 or not no_traceback("absolute path", rc, out, err):
    fail("absolute path: exit code %d\n%s" % (rc, err[-2000:]))
check_xmf(os.path.join(data2, "run2.xmf"), h5b, "absolute path")

# same-directory case still works
h5c = os.path.join(run_dir, "local.h5")
make_h5(h5c)
rc, out, err = run(["local.h5"], run_dir)
if rc != 0 or not no_traceback("cwd path", rc, out, err):
    fail("cwd path: exit code %d" % rc)
check_xmf(os.path.join(run_dir, "local.xmf"), h5c, "cwd path")

# ---------- part 2: bad arguments ----------
def bad(label, args, must_name=None, no_xmf=None):
    rc, out, err = run(args, run_dir)
    if not no_traceback(label, rc, out, err):
        return
    both = out + "\n" + err
    if "usage" not in both.lower():
        fail("%s: no usage message printed (stdout=%r stderr=%r)" % (label, out, err))
    if must_name is not None and must_name not in both:
        fail("%s: diagnostic does not name the offending file %r" % (label, must_name))
    if no_xmf is not None and os.path.exists(no_xmf):
        fail("%s: an .xmf file was written for invalid input" % label)

bad("no arguments", [])
bad("too many arguments", [h5c, h5c])
bad("-h", ["-h"])
bad("--help", ["--help"])
missing = os.path.join(scratch, "nowhere", "missing.h5")
bad("nonexistent file", [missing], must_name=missing,
    no_xmf=os.path.join(scratch, "nowhere", "missing.xmf"))
junk = os.path.join(run_dir, "junk.h5")
with open(junk, "w") as fh:
    fh.write("this is not an HDF5 file\n")
bad("non-HDF5 file", ["junk.h5"], must_name="junk.h5",
    no_xmf=os.path.join(run_dir, "junk.xmf"))

if failures:
    print("%d check(s) failed" % len(failures))
    sys.exit(1)
print("all checks passed")
PYEOF

if python3 "$SCRATCH/check.py" "$SCRIPT" "$SCRATCH"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
