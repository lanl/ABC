#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

PYSRC="$SRC/src/python/truchas"
if [ ! -f "$PYSRC/TruchasStudy.py" ]; then
  echo "TruchasStudy.py not found"
  echo FAIL
  exit 1
fi

# Build a minimal importable 'truchas' package from the real sources
# (the full package needs generated config files from a CMake build).
PKG="$SCRATCH/pkg/truchas"
mkdir -p "$PKG"
for f in TruchasStudy.py TruchasDatabase.py TruchasData.py TruchasEMData.py truchas_geometry.py; do
  cp "$PYSRC/$f" "$PKG/"
done
mkdir -p "$SCRATCH/pkg/fortran_write"
echo "" > "$SCRATCH/pkg/fortran_write/__init__.py"
cat > "$PKG/__init__.py" <<'PYEOF'
from .TruchasData import *
from .TruchasEMData import TruchasEMData
from .TruchasStudy import *
from .TruchasDatabase import *
PYEOF

cat > "$SCRATCH/test_restarts.py" <<'PYEOF'
import os, sys, time
import numpy as np
import h5py

sys.path.insert(0, os.path.join(os.environ["VERIFY_SCRATCH"], "pkg"))
import truchas
from truchas.TruchasStudy import TruchasStudy
from truchas.TruchasDatabase import TruchasDatabase

scratch = os.environ["VERIFY_SCRATCH"]
work = os.path.join(scratch, "work")
os.makedirs(work)
os.chdir(work)

dbdir = os.path.join(work, "db")
os.makedirs(dbdir)
tdb = TruchasDatabase(dbdir)

def make_run(tag):
    infile = os.path.join(work, f"run_{tag}.inp")
    with open(infile, "w") as fh: fh.write("&MESH /\n")
    outdir = os.path.join(work, f"run_{tag}_output")
    os.makedirs(outdir)
    h5 = os.path.join(outdir, f"run_{tag}.h5")
    with h5py.File(h5, "w") as f:
        g = f.create_group("Simulations/MAIN/Non-series Data")
        g.create_dataset("CELLMAP", data=np.arange(1, 5, dtype=np.int32))
        g.create_dataset("NODEMAP", data=np.arange(1, 9, dtype=np.int32))
    return infile, outdir

cases = ["missing", "fresh", "stale", "fresh2", "stale2", "missing2"]
reps = {c: {"case": c, "x": float(i)} for i, c in enumerate(cases)}
for c in cases:
    infile, outdir = make_run(c)
    tdb.donate(reps[c], infile, outdir)

for c in cases:
    assert tdb.exists(reps[c]), c

def h5_path(c):
    o = tdb.truchas_output(reps[c])
    return o.filename

rdir = os.path.join(work, "restarts")
os.makedirs(rdir)
gen = os.path.join(rdir, "{}.restart")
def rpath(c):
    return gen.format(TruchasDatabase.identifier(reps[c]))

T0 = 1_600_000_000
for c in cases:
    os.utime(h5_path(c), (T0, T0))
for c in cases:
    if c.startswith("missing"):
        continue
    with open(rpath(c), "w") as fh: fh.write("ORIGINAL\n")
    if c.startswith("fresh"):
        os.utime(rpath(c), (T0 + 5000, T0 + 5000))
    else:
        os.utime(rpath(c), (T0 - 5000, T0 - 5000))

study = TruchasStudy(None, tdb, 1, njobs=1)
study.write_restarts([reps[c] for c in cases], restart_filename_generator=gen,
                     restart_writer=_writer)
PYEOF
# writer must be a module-level function in __main__; prepend it
python3 - "$SCRATCH/test_restarts.py" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
writer = '''
def _writer(output, restart_filename):
    with open(restart_filename, "w") as fh:
        fh.write("REGENERATED\\n")
'''
marker = "study = TruchasStudy("
s = s.replace(marker, writer + "\n" + marker, 1)
s += '''
fail = False
for c in cases:
    p = rpath(c)
    content = open(p).read().strip() if os.path.isfile(p) else None
    expect = "ORIGINAL" if c.startswith("fresh") else "REGENERATED"
    status = "ok" if content == expect else "WRONG"
    if content != expect: fail = True
    print(f"case {c:9s}: restart content={content!r} expected={expect!r} [{status}]")
if fail:
    sys.exit(1)

# Second invocation: everything is now up to date, nothing must be rewritten.
for c in cases:
    with open(rpath(c), "w") as fh: fh.write("ORIGINAL\\n")
    os.utime(rpath(c), (T0 + 9000, T0 + 9000))
study.write_restarts([reps[c] for c in cases], restart_filename_generator=gen,
                     restart_writer=_writer)
for c in cases:
    content = open(rpath(c)).read().strip()
    if content != "ORIGINAL":
        print(f"second pass: case {c} was regenerated although up to date")
        sys.exit(1)

# Third: make one output newer than its restart again -> only that one regenerated.
os.utime(h5_path("fresh"), (T0 + 20000, T0 + 20000))
study.write_restarts([reps[c] for c in cases], restart_filename_generator=gen,
                     restart_writer=_writer)
for c in cases:
    content = open(rpath(c)).read().strip()
    expect = "REGENERATED" if c == "fresh" else "ORIGINAL"
    if content != expect:
        print(f"third pass: case {c} content={content!r} expected={expect!r}")
        sys.exit(1)
print("ALL CHECKS OK")
'''
open(p, "w").write(s)
PYEOF

cd "$SCRATCH"
if VERIFY_SCRATCH="$SCRATCH" timeout 300 python3 "$SCRATCH/test_restarts.py"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
