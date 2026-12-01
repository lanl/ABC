#!/bin/bash
# Hidden verifier: microwave EM heat must scale linearly with waveguide power
# when the stored heat source is reused (rescaled) instead of recomputed.
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source root inside the workspace
if [[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]]; then
  TSRC="$SRC"
elif [[ -f "$SRC/truchas/CMakeLists.txt" && -d "$SRC/truchas/src/truchas" ]]; then
  TSRC="$SRC/truchas"
else
  fail "cannot find Truchas source tree under $SRC"
fi

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { tail -80 "$SCRATCH/build.log"; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && { EXE="$c"; break; }
done
[[ -n "$EXE" ]] || fail "truchas executable not found"

RUN="$SCRATCH/run"
mkdir -p "$RUN"

# Write deck template; POWERSPEC is replaced per case
cat > "$RUN/template.inp" <<'EOF'
SINGLE-PORT WAVEGUIDE WITH TIME-DEPENDENT POWER

&MESH
  x_axis%coarse_grid = -0.04318, 0.04318
  y_axis%coarse_grid = -0.02159, 0.02159
  z_axis%coarse_grid = -0.2, 0.2
  x_axis%intervals = 9
  y_axis%intervals = 4
  z_axis%intervals = 40
/

&OUTPUTS
  output_t = 0.0, 3.0
  output_dt = 0.5
/

&NUMERICS
  dt_init = 0.05
  dt_grow = 1.0
  dt_max = 0.05
/

&PHYSICS
  microwave_heating = T
  materials = 'dielectric', 'VOID'
/

&DIFFUSION_SOLVER
  abs_temp_tol = 0
  rel_temp_tol = 1e-4
  abs_enthalpy_tol = 0
  rel_enthalpy_tol = 1e-4
/

&BODY
  surface_name = 'plane'
  axis = 'z'
  material_name = 'dielectric'
  temperature = 300.0
/

&BODY
  surface_name = 'background'
  material_name = 'VOID'
  temperature = 300.0
/

&THERMAL_BC
  name = 'adiabatic'
  type = 'flux'
  face_set_ids = 1, 2, 3, 4, 5, 6
  flux = 0.0
/

&EM_MESH
  x_axis%coarse_grid = -0.04318, 0.04318
  y_axis%coarse_grid = -0.02159, 0.02159
  z_axis%coarse_grid = -0.2, 0.2
  x_axis%intervals = 9
  y_axis%intervals = 6
  z_axis%intervals = 50
/

&MICROWAVE_HEATING
  wg_port_bc = 'waveguide port'
POWERSPEC
  frequency = 2.45d9
  prop_change_threshold = 0.6
/

&FDME_SOLVER
  solver_type = 'minres'
  rel_tol = 1e-12
  max_iter = 100000
  precon_type = 'ssor'
  ssor_num_cycles = 1
  print_level = 0
  graphics_output = F
/

&ELECTROMAGNETIC_BC
  name = 'walls'
  type = 'pec'
  face_set_ids = 1, 2, 3, 4, 6
/

&ELECTROMAGNETIC_BC
  name = 'waveguide port'
  type = 'wg-port'
  face_set_ids = 5
  center = 0.0, 0.0, -0.2
  x_axis = 1.0, 0.0, 0.0
  y_axis = 0.0, 1.0, 0.0
  x_width = 0.08636
  y_width = 0.04318
/

&MATERIAL
  name = 'dielectric'
  density = 100.0
  specific_heat = 100.0
  conductivity = 1.0
  relative_permittivity = 4.0
  dielectric_loss_tangent = 0.025
/
EOF

mkdeck() { # name powerspec
  python3 - "$RUN/template.inp" "$RUN/$1.inp" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read().replace("POWERSPEC", sys.argv[3])
open(sys.argv[2], "w").write(s)
PY
}

mkdeck step  $'  times = 1.0, 2.0\n  powers(1,1) = 120.0\n  powers(1,2) = 30.0\n  powers(1,3) = 300.0'
mkdeck p120  '  powers = 120.0'
mkdeck p30   '  powers = 30.0'
mkdeck p300  '  powers = 300.0'

for c in step p120 p30 p300; do
  echo "== run $c"
  ( cd "$RUN" && timeout 600 mpiexec -n 2 "$EXE" -o:"$RUN/${c}_out" -f "$RUN/$c.inp" > "$RUN/$c.stdout" 2>&1 ) \
    || { tail -40 "$RUN/$c.stdout"; fail "truchas run $c failed"; }
done

echo "== compare"
PYTHONPATH="$TRUCHAS_BUILD_DIR/src/python${PYTHONPATH:+:$PYTHONPATH}" python3 - "$RUN" <<'PY' || fail "heat-source comparison failed"
import sys, os
import numpy as np
import truchas

run = sys.argv[1]
def load(name):
    return truchas.TruchasData(os.path.join(run, f"{name}_out", f"{name}.h5"))

def q_at(d, t):
    for i in range(1, d.num_series() + 1):
        if abs(d.time(i) - t) < 1e-9:
            return np.asarray(d.field(i, "Joule_P"), dtype=float)
    raise SystemExit(f"no output at t={t}")

step = load("step")
ref = {p: q_at(load(f"p{p}"), 0.5) for p in (120, 30, 300)}

ok = True
def check(label, test, gold, rtol=1e-5):
    global ok
    scale = np.max(np.abs(gold))
    if not np.isfinite(test).all() or scale <= 0:
        print(f"{label}: invalid data"); ok = False; return
    err = np.max(np.abs(test - gold)) / scale
    tsum, gsum = test.sum(), gold.sum()
    print(f"{label}: max rel err {err:.3e}  (sum test {tsum:.6e}, ref {gsum:.6e}, ratio {tsum/gsum:.6f})")
    if err > rtol: ok = False

# sanity: freshly computed sources are themselves proportional to power
check("sanity p30/p120 computed", ref[30], 0.25 * ref[120])
check("sanity p300/p120 computed", ref[300], 2.5 * ref[120])

# time-dependent run vs freshly computed constant-power runs
for t, p in ((0.5, 120), (1.5, 30), (2.5, 300), (3.0, 300)):
    check(f"step run t={t} (P={p} W)", q_at(step, t), ref[p])

if not ok:
    raise SystemExit(1)
PY

echo PASS
