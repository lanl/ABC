#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

SCRIPT="$SRC/src/python/bin/write-restart.py.in"
if [[ ! -f $SCRIPT ]]; then
  echo "missing $SCRIPT"; echo FAIL; exit 1
fi

STUB="$SCRATCH/stub"
mkdir -p "$STUB/truchas" "$STUB/fortran_write" "$STUB/scipy"

cat > "$STUB/scipy/__init__.py" <<'PY'
from numpy import *
PY

cat > "$STUB/truchas/__init__.py" <<'PY'
import json
import numpy as np

class _View(dict):
    pass

class TruchasData:
    def __init__(self, filename):
        self.filename = filename
        with open(filename) as f:
            meta = json.load(f)
        self._cycles = meta["cycles"]
        self.ncell = 2
        self.nnode = 3
        self._cellmap = np.arange(self.ncell)
        self._root = {
            "Simulations/MAIN/Non-series Data/": _View(),
            "Meshes/DEFAULT/Element Connectivity": np.ones((self.ncell, 8), dtype=np.int32),
            "Simulations/MAIN/Non-series Data/NODEMAP": np.arange(1, self.nnode + 1),
        }

    def num_series(self):
        return len(self._cycles)

    def cycle(self, sid):
        return self._cycles[sid - 1]

    def time(self, sid):
        return float(sid)

    def time_step(self, sid):
        return 0.1

    def field_names(self, sid=1):
        return ["Z_RHO", "Z_TEMP", "Z_ENTHALPY"]

    def field(self, sid, name):
        return np.zeros(self.ncell)

    def field_node(self, sid, name):
        return np.zeros(self.nnode)

    def node_coordinates(self):
        return np.zeros((self.nnode, 3))
PY

cat > "$STUB/fortran_write/__init__.py" <<'PY'
class FortranWrite:
    def __init__(self, filename):
        self._f = open(filename, "w")
        self._f.write("STUBRESTART\n")
        self._f.flush()
    def _w(self, x):
        self._f.write(repr(x)[:40] + "\n"); self._f.flush()
    def write_i4x0(self, x): self._w(x)
    def write_r8x0(self, x): self._w(x)
    def write_str(self, x): self._w(x)
    def write_i4x1(self, x): self._w(list(x))
    def write_r8x1(self, x): self._w(list(x))
    def write_i8x2(self, x): self._w(x)
PY

export PYTHONPATH="$STUB"
export PYTHONDONTWRITEBYTECODE=1

DATA="$SCRATCH/data"
mkdir -p "$DATA"
echo '{"cycles": [0, 20, 40]}' > "$DATA/run1.h5"
echo '{"cycles": [0, 7]}' > "$DATA/my.case.h5"

fails=0
ok()  { echo "ok:   $*"; }
bad() { echo "FAIL: $*"; fails=$((fails+1)); }

run() { # cwd, args...
  local cwd=$1; shift
  ( cd "$cwd" && python3 "$SCRIPT" "$@" ) > "$SCRATCH/last.log" 2>&1
  local rc=$?
  if [[ $rc -ne 0 ]]; then sed 's/^/    /' "$SCRATCH/last.log"; fi
  return $rc
}

is_restart() { [[ -f $1 ]] && head -n1 "$1" | grep -qx STUBRESTART; }

data_clean() {
  local n
  n=$(ls -A "$DATA" | wc -l)
  [[ $n -eq 2 ]]
}

# Case 1: absolute h5 path, default cycle (last), no -o
W1="$SCRATCH/w1"; mkdir -p "$W1"
if run "$W1" "$DATA/run1.h5"; then
  if is_restart "$W1/run1.restart.40"; then ok "case1 default name in cwd"; else bad "case1: $W1/run1.restart.40 not written"; fi
  if data_clean; then ok "case1 nothing written beside h5"; else bad "case1: file written in h5 directory: $(ls -A "$DATA")"; fi
  [[ $(ls -A "$W1" | wc -l) -eq 1 ]] || bad "case1: unexpected files in cwd: $(ls -A "$W1")"
else
  bad "case1: script failed"
fi
rm -f "$DATA"/*.restart.* 2>/dev/null

# Case 2: relative h5 path with -n, no -o
W2="$SCRATCH/w2"; mkdir -p "$W2"
if run "$W2" -n 20 "../data/run1.h5"; then
  if is_restart "$W2/run1.restart.20"; then ok "case2 relative path, -n 20"; else bad "case2: $W2/run1.restart.20 not written ($(ls -A "$W2"))"; fi
  data_clean || bad "case2: file written in h5 directory: $(ls -A "$DATA")"
else
  bad "case2: script failed"
fi
rm -f "$DATA"/*.restart.* 2>/dev/null

# Case 3: h5 basename with extra dots, nested cwd
W3="$SCRATCH/w3/deeper"; mkdir -p "$W3"
if run "$W3" "$DATA/my.case.h5"; then
  if is_restart "$W3/my.case.restart.7"; then ok "case3 dotted basename"; else bad "case3: $W3/my.case.restart.7 not written ($(ls -A "$W3"))"; fi
  data_clean || bad "case3: file written in h5 directory: $(ls -A "$DATA")"
else
  bad "case3: script failed"
fi
rm -f "$DATA"/*.restart.* 2>/dev/null

# Case 4: explicit relative -o into a missing directory
W4="$SCRATCH/w4"; mkdir -p "$W4"
if run "$W4" -n 20 -o newdir/foo.restart "$DATA/run1.h5"; then
  if is_restart "$W4/newdir/foo.restart"; then ok "case4 -o relative with new parent dir"; else bad "case4: $W4/newdir/foo.restart not written"; fi
  data_clean || bad "case4: file written in h5 directory"
else
  bad "case4: script failed"
fi

# Case 5: explicit absolute -o
W5="$SCRATCH/w5"; mkdir -p "$W5"
OUT5="$SCRATCH/abs_out/bar.rst"
if run "$W5" -o "$OUT5" "$DATA/run1.h5"; then
  if is_restart "$OUT5"; then ok "case5 -o absolute"; else bad "case5: $OUT5 not written"; fi
  [[ $(ls -A "$W5" | wc -l) -eq 0 ]] || bad "case5: unexpected files in cwd: $(ls -A "$W5")"
else
  bad "case5: script failed"
fi

# Case 6: -l writes nothing
W6="$SCRATCH/w6"; mkdir -p "$W6"
if run "$W6" -l "$DATA/run1.h5"; then
  if [[ $(ls -A "$W6" | wc -l) -eq 0 ]] && data_clean; then ok "case6 -l writes nothing"; else bad "case6: -l wrote files"; fi
else
  bad "case6: script failed"
fi

if [[ $fails -eq 0 ]]; then
  echo PASS
  exit 0
else
  echo "$fails check(s) failed"
  echo FAIL
  exit 1
fi
