#!/bin/bash
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[ -f "$SRC/truchas/CMakeLists.txt" ] && SRC="$SRC/truchas"
[ -f "$SRC/CMakeLists.txt" ] || fail "no Truchas source tree at $SRC"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { tail -40 "$SCRATCH/build.log" >&2; fail "build failed"; }

BIN=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [ -f "$c" ] && [ -x "$c" ] && BIN="$c"
done
[ -n "$BIN" ] || fail "truchas executable not found"

RUN="$SCRATCH/run"
mkdir -p "$RUN"

# Lumped (Biot ~ 0) single cell cooling by HTC on all faces:
#   dT/dt = -6 (T - 1), T(0) = 3.  Backward Euler gives T_n = 1 + 2/prod(1+6 dt_i).
make_deck() {  # $1=name  $2=flag line  $3=numerics body  $4=t_end
  cat > "$RUN/$1.inp" <<EOF
&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 1
  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals   = 1
  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals   = 1
/
&OUTPUTS
  output_t = 0.0, $4
  output_dt = $4
/
&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/
&DIFFUSION_SOLVER
  stepping_method    = 'Adaptive BDF2'
  abs_temp_tol       = 1.0e-10
  rel_temp_tol       = 0.0
  abs_enthalpy_tol   = 1.0e-10
  rel_enthalpy_tol   = 0.0
  nlk_tol            = 0.001
  max_nlk_itr        = 20
  nlk_preconditioner = 'ssor'
  $2
/
&NUMERICS
$3
/
&THERMAL_BC
  name = 'cooling'
  type = 'htc'
  face_set_ids = 1, 2, 3, 4, 5, 6
  htc = 1.0
  ambient_temp = 1.0
/
&BODY
  surface_name = 'background'
  material_name = 'stuff'
  temperature = 3.0
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  specific_heat = 1.0
  conductivity = 1.0e6
/
EOF
}

run_deck() {  # $1=name
  ( cd "$RUN" && timeout 300 mpiexec -n 1 "$BIN" -o:"$RUN/out_$1" -f "$1.inp" > "$RUN/$1.stdout" 2>&1 )
  local rc=$?
  if [ $rc -ne 0 ] || [ ! -f "$RUN/out_$1/$1.h5" ]; then
    tail -40 "$RUN/$1.stdout" >&2
    return 1
  fi
  return 0
}

GROW_NUM=$'  dt_init = 0.0625\n  dt_grow = 2.0\n  dt_max  = 0.25\n  dt_min  = 1.0e-8'
CONST_NUM=$'  dt_constant = 0.125'

make_deck be_grow  'use_backward_euler = .true.' "$GROW_NUM" 1.1875
make_deck be_const 'use_backward_euler = .true.' "$CONST_NUM" 1.0
make_deck bdf2_def ''                             "$GROW_NUM" 1.1875
make_deck bdf2_off 'use_backward_euler = .false.' "$GROW_NUM" 1.1875

for d in be_grow be_const bdf2_def bdf2_off; do
  run_deck $d || fail "truchas run '$d' failed"
done

python3 - "$RUN" <<'PYEOF' || fail "numerical checks failed"
import sys, h5py, numpy as np
run = sys.argv[1]
def final(name):
    f = h5py.File(f"{run}/out_{name}/{name}.h5", "r")
    s = f["Simulations/MAIN/Series Data"]
    keys = sorted(s.keys(), key=lambda k: int(k.split()[-1]))
    last = s[keys[-1]]
    return float(last.attrs["time"]), int(last.attrs["cycle"]), np.array(last["Z_TEMP"][:], dtype=float)

ok = True
def check(cond, msg):
    global ok
    print(("PASS: " if cond else "FAIL: ") + msg)
    ok = ok and cond

# Backward Euler with growing steps: 0.0625, 0.125, 0.25, 0.25, 0.25, 0.25
t, c, T = final("be_grow")
exact = 1.0 + 2.0 / ((1+6*0.0625)*(1+6*0.125)*(1+6*0.25)**4)
check(abs(t - 1.1875) < 1e-9, f"be_grow reached t_end (t={t})")
check(c == 6, f"be_grow took 6 cycles (got {c})")
check(T.size == 1 and abs(T[0] - exact) < 2e-5, f"be_grow T={T} expected {exact:.8f}")

# Backward Euler with constant dt=0.125, 8 steps
t, c, T = final("be_const")
exact = 1.0 + 2.0 / (1+6*0.125)**8
check(abs(t - 1.0) < 1e-9, f"be_const reached t_end (t={t})")
check(c == 8, f"be_const took 8 cycles (got {c})")
check(T.size == 1 and abs(T[0] - exact) < 2e-5, f"be_const T={T} expected {exact:.8f}")

# Default (flag absent) and explicit .false. must be identical and must NOT be backward Euler
t1, c1, T1 = final("bdf2_def")
t2, c2, T2 = final("bdf2_off")
check(c1 == c2 and abs(t1-t2) < 1e-12 and np.allclose(T1, T2, rtol=0, atol=1e-12),
      "use_backward_euler=.false. identical to default")
be = 1.0 + 2.0 / ((1+6*0.0625)*(1+6*0.125)*(1+6*0.25)**4)
check(not (c1 == 6 and abs(T1[0] - be) < 1e-3), f"default run is not backward Euler (cycles={c1}, T={T1})")
sys.exit(0 if ok else 1)
PYEOF

# Existing BDF2 regression behaviour must be unchanged.
for t in ds1 ds3 1d-ss-hc-xlinear-hex; do
  n=$(/opt/truchas-tools/test-truchas.sh -R "^${t}\$" -N 2>/dev/null | grep -c "Test *#")
  [ "$n" = "1" ] || fail "regression test $t not found"
done
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R '^(ds1|ds3|1d-ss-hc-xlinear-hex)$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -60 "$SCRATCH/ctest.log" >&2; fail "existing regression tests failed"; }

echo PASS
