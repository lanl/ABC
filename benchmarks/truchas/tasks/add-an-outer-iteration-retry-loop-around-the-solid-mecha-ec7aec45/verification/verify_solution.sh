#!/bin/bash
# Hidden verifier: solid-mechanics outer (restart) iterations for contact.
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { tail -80 "$SCRATCH/build.log"; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"
export PYTHONPATH="$TRUCHAS_BUILD_DIR/src/python${PYTHONPATH:+:$PYTHONPATH}"

MESHDIR="$SRC/test/contact-box-open"
[[ -f "$MESHDIR/rotated-cube.exo" ]] || fail "missing test/contact-box-open/rotated-cube.exo"

# ---------------------------------------------------------------- decks
contact_deck() { # $1 = extra SOLID_MECHANICS lines
cat <<EOF
&OUTPUTS
  output_t = 0.0, 50.0, 53.0, 150.0
  output_dt = 100.0, 100.0, 100.0
/
&MESH
  mesh_file = 'rotated-cube.exo'
  coordinate_scale_factor = 0.01
  interface_side_sets = 10
/
&PHYSICS
  materials = 'aluminum'
  heat_transport = .true.
  solid_mechanics = .true.
/
&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-5
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-5
  nlk_tol = 0.01
  nlk_preconditioner = 'hypre_amg'
  pc_amg_cycles = 2
  verbose_stepping = .true.
/
&SOLID_MECHANICS
  rel_stress_tol = 1e-15
  nlk_max_vectors = 10
$1
/
&NUMERICS
  dt_init = 1.0
  dt_grow = 5.0
  dt_max = 5.0
  dt_min = 1.0e-3
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1, 2
  material_name = 'aluminum'
  temperature = 308.0
/
&THERMAL_BC
  name = 'ends'
  type = 'temperature'
  face_set_ids = 1, 2
  temp_func = 'applied temperature profile'
/
&FUNCTION
  name = 'applied temperature profile'
  type = 'smooth step'
  smooth_step_x0 = 0.0
  smooth_step_y0 = 308.0
  smooth_step_x1 = 100.0
  smooth_step_y1 = 288.0
/
&THERMAL_BC
  name = 'lateral sides'
  type = 'flux'
  face_set_ids = 3, 4, 5, 6
  flux = 0.0
/
&THERMAL_BC
  name = 'gap interface'
  type = 'interface-htc'
  face_set_ids = 10
  htc = 1.0e4
/
&SOLID_MECHANICS_BC
  name = 'ends'
  face_set_ids = 1, 2, 3, 5, 6
  type = 'displacement-n'
  displacement = 0
/
&SOLID_MECHANICS_BC
  name = 'gap interface'
  face_set_ids = 10
  type = 'gap-contact'
/
&MATERIAL
  name = 'aluminum'
  density = 2.7e3
  specific_heat = 9.0e2
  conductivity = 2.4e2
  tm_ref_density = 2.7e3
  tm_ref_temp = 298.0
  tm_linear_cte = 2.2e-5
  tm_lame1 = 5.20e+10
  tm_lame2 = 2.60e+10
/
EOF
}

stretch_deck() { # $1 = extra SOLID_MECHANICS lines ; no contact
cat <<EOF
&MESH
  x_axis%coarse_grid = 0.0, 1.0
  y_axis%coarse_grid = 0.0, 1.0
  z_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 80
  y_axis%intervals   = 4
  z_axis%intervals   = 4
/
&OUTPUTS
  output_t = 0.0, 1.0
  output_dt = 1.0
/
&NUMERICS
  dt_init = 1.0
  dt_max  = 1.0
/
&PHYSICS
  materials = 'stuff'
  solid_mechanics = .true.
/
&SOLID_MECHANICS
  nlk_max_vectors = 0
  preconditioning_steps = 1
$1
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 1
  tm_lame2 = 1
  tm_ref_density = 1.0
  tm_ref_temp = 1.0
  tm_linear_cte = 0.0
  ref_temp = 1.0
  ref_enthalpy = 0.0
  specific_heat = 1.0
  conductivity = 1.0
/
&BODY
  surface_name = 'from mesh file'
  material_name = 'stuff'
  mesh_material_number = 1
  temperature = 1.0
/
&SOLID_MECHANICS_BC
  name = 'displx'
  face_set_ids = 1
  type = 'displacement-x'
  displacement = 0
/
&SOLID_MECHANICS_BC
  name = 'disply'
  face_set_ids = 1
  type = 'displacement-y'
  displacement = 0
/
&SOLID_MECHANICS_BC
  name = 'displz'
  face_set_ids = 1
  type = 'displacement-z'
  displacement = 0
/
&SOLID_MECHANICS_BC
  name = 'displn'
  face_set_ids = 2
  type = 'displacement-x'
  displacement = 1
/
EOF
}

# run_case NAME KIND NP EXPECT(pass|fail) "SOLID_MECHANICS extra lines"
run_case() {
  local name=$1 kind=$2 np=$3 expect=$4 extra=$5
  local d="$SCRATCH/case-$name"
  mkdir -p "$d"
  if [[ $kind == contact ]]; then
    cp "$MESHDIR/rotated-cube.exo" "$d/"
    contact_deck "$extra" > "$d/$name.inp"
  else
    stretch_deck "$extra" > "$d/$name.inp"
  fi
  local rc=0
  (cd "$d" && timeout 600 mpiexec -n "$np" "$EXE" "$name.inp" > run.log 2>&1) || rc=$?
  echo "   case $name ($kind, np=$np, expect $expect): exit $rc"
  if [[ $expect == pass ]]; then
    if [[ $rc -ne 0 ]]; then
      grep -E "FATAL|ERROR" "$d/run.log" | head -5 || true
      fail "case $name expected to run to completion"
    fi
    python3 - "$d/${name}_output/$name.h5" "$kind" <<'PY' || fail "case $name produced wrong results"
import sys
import numpy as np
import truchas
h5, kind = sys.argv[1], sys.argv[2]
o = truchas.TruchasData(h5)
n = o.num_series()
t = o.time(n)
if kind == "contact":
    assert abs(t - 150.0) < 1e-6, f"final time {t}"
    sig = o.field(n, "sigma")
    gold = np.array([7.62665e6, 1.90666e6, 5.71999e6, 3.81333e6, 6.60487e6, 3.30244e6])
    err = np.max(np.abs(sig - gold) / np.abs(gold))
    assert err < 1e-4, f"final stress rel err {err}"
    sig1 = o.field(1, "sigma")
    gold1 = np.array([-2.288e7, -5.720e6, -1.716e7])
    err1 = np.max(np.abs(sig1[:, :3] - gold1) / np.abs(gold1))
    assert err1 < 1e-4, f"initial stress rel err {err1}"
else:
    assert abs(t - 1.0) < 1e-9, f"final time {t}"
    d = o.field(n, "Displacement")
    assert abs(d[:, 0].max() - 1.0) < 1e-6 and abs(d[:, 0].min()) < 1e-6, "displacement BCs"
    s = o.field(n, "sigma")
    assert np.all(np.isfinite(s))
    assert 2.0 < s[:, 0].max() < 3.5, f"sigma_xx max {s[:,0].max()}"
print("     results ok")
PY
  else
    [[ $rc -ne 0 ]] || fail "case $name expected to abort (solver must not converge within the given limits)"
    if grep -qiE "error reading SOLID_MECHANICS|Cannot match namelist" "$d/run.log"; then
      grep -iE "FATAL" "$d/run.log" | head -3 || true
      fail "case $name aborted while reading the SOLID_MECHANICS namelist"
    fi
  fi
}

echo "== behavioural cases"
# Contact: generous retries allowed -> converges (a single attempt cannot)
run_case c_retry20   contact 4 pass "  maximum_iterations = 40
  maximum_outer_iterations = 20"
# Contact: default outer iterations (5) -> converges where a single attempt cannot
run_case c_default   contact 4 pass "  maximum_iterations = 40"
# Contact: one outer iteration == no retry -> must abort
run_case c_retry1    contact 4 fail "  maximum_iterations = 40
  maximum_outer_iterations = 1"
# No contact: default maximum_iterations must be 500 (needs ~140 iterations)
run_case s_defmax    stretch 1 pass ""
# No contact: keyword accepted, ignored (pinned to 1)
run_case s_outer_ok  stretch 1 pass "  maximum_iterations = 300
  maximum_outer_iterations = 20"
run_case s_pinned_a  stretch 1 fail "  maximum_iterations = 3
  maximum_outer_iterations = 20"
run_case s_pinned_b  stretch 1 fail "  maximum_iterations = 60
  maximum_outer_iterations = 20"

echo "== regression gate: existing solid-mechanics contact tests"
/opt/truchas-tools/test-truchas.sh -N -R 'contact' > "$SCRATCH/list.log" 2>&1 || true
ntests=$(grep -cE '^ *Test +#' "$SCRATCH/list.log" || true)
[[ "$ntests" -ge 6 ]] || { cat "$SCRATCH/list.log"; fail "expected >=6 contact tests, found $ntests"; }
/opt/truchas-tools/test-truchas.sh -R 'contact' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -60 "$SCRATCH/ctest.log"; fail "existing contact regression tests failed"; }
grep -E "tests passed" "$SCRATCH/ctest.log" || true

echo PASS
