#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]]; then
  :
elif [[ -f "$SRC/truchas/CMakeLists.txt" && -d "$SRC/truchas/src/truchas" ]]; then
  SRC="$SRC/truchas"
else
  echo "cannot locate Truchas source under $SRC"; echo FAIL; exit 1
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log"; fail "configure"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { tail -40 "$SCRATCH/build.log"; fail "build"; }

EXE="$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE="$(find "$TRUCHAS_BUILD_DIR/src/truchas" -maxdepth 1 -type f -name 't-*' -perm -u+x | head -1)"
fi
[[ -n "$EXE" && -x "$EXE" ]] || fail "truchas executable not found"

RUN="$SCRATCH/run"; mkdir -p "$RUN"
cp "$SRC/test/em1/em-qcyl-hex-void.gen" "$SRC/test/em1/em-qcyl-tet.gen" "$RUN/"
EM1="$SRC/test/em1/em1.inp"
grep -q 'max_source_cycles *= *4' "$EM1" || fail "unexpected em1.inp"
grep -q 'max_iter *= *100' "$EM1" || fail "unexpected em1.inp"
sed 's/max_source_cycles *= *4/max_source_cycles = 1/' "$EM1" > "$RUN/nc.inp"
sed -e 's/max_source_cycles *= *4/max_source_cycles = 1/' -e 's/max_iter *= *100/max_iter = 1/' "$EM1" > "$RUN/sf.inp"

cd "$RUN"
echo "== check 1: non-converged TDME solve must be recoverable"
set +e
timeout 600 mpiexec -n 1 "$EXE" nc.inp > nc.log 2>&1
rc=$?
set -e
grep -n "COMPUTE_JOULE_HEAT\|FATAL\|terminated" nc.log || true
[[ $rc -eq 0 ]] || fail "non-converged run exited with status $rc"
grep -qi "truchas terminated normally" nc.log || fail "non-converged run did not terminate normally"
grep -qi "not converged to steady-state" nc.log || fail "non-convergence warning not reported"
grep -qiE "^ *FATAL" nc.log && fail "FATAL message in non-converged run"
[[ -f nc_output/nc.h5 ]] || fail "no h5 output"

echo "== check 2: Joule heat values in non-converged run"
PYTHONPATH="$TRUCHAS_BUILD_DIR/src/python" python3 - <<'PY' || fail "Joule heat values"
import sys, numpy as np, truchas
o = truchas.TruchasData('nc_output/nc.h5')
r = o.region(11, 12)
def q(c):
    sid = o.series_id(c)
    return o.time(sid), np.asarray(o.field(sid, 'Joule_P')[r])
ref = {0: (2361.2672179508704, 82009.48971415995),
       6: (9445.068871803482, 328037.9588566398),
       16: (3600.011255072032, 131073.27263350147)}
bad = 0
for c, (rmax, rsum) in ref.items():
    t, v = q(c)
    for name, val, rv in (("max", v.max(), rmax), ("sum", v.sum(), rsum)):
        err = abs(val - rv) / abs(rv)
        print(f"cycle {c} t={t}: {name}={val:.10e} ref={rv:.10e} relerr={err:.2e}")
        if err > 1e-6: bad += 1
_, q0 = q(0)
for c in range(1, 6):
    _, v = q(c)
    if np.max(np.abs(v - q0)) > 1e-10 * np.max(np.abs(q0)): print("not constant", c); bad += 1
_, q6 = q(6)
if np.max(np.abs(q6 - 4*q0)) > 1e-8 * np.max(np.abs(q6)): print("scaled heat not 4x"); bad += 1
for c in range(11, 16):
    _, v = q(c)
    if np.max(np.abs(v)) != 0.0: print("expected zero heat", c); bad += 1
print("bad =", bad)
sys.exit(1 if bad else 0)
PY

echo "== check 3: genuine TDME time-step failure must still abort"
set +e
timeout 600 mpiexec -n 1 "$EXE" sf.inp > sf.log 2>&1
rc=$?
set -e
grep -n "FATAL\|terminated" sf.log || true
[[ $rc -ne 0 ]] || fail "time-step failure run did not abort"
grep -qi "truchas terminated normally" sf.log && fail "time-step failure run terminated normally"

echo "== check 4: existing EM regression tests"
cd "$SCRATCH"
/opt/truchas-tools/test-truchas.sh -R '^em[123]$' -N > list.log 2>&1 || true
grep -q "Total Tests: 3" list.log || { cat list.log; fail "em1-3 tests not found"; }
/opt/truchas-tools/test-truchas.sh -R '^em[123]$' > tests.log 2>&1 || { tail -60 tests.log; fail "em regression tests"; }
grep -q "100% tests passed" tests.log || { tail -30 tests.log; fail "em regression tests"; }

echo PASS
