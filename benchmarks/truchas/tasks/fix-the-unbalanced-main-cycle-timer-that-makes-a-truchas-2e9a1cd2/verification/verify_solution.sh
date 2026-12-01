#!/bin/bash
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { tail -40 "$SCRATCH/build.log"; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && { EXE="$c"; break; }
done
[[ -n "$EXE" ]] || fail "truchas executable not found"

write_deck() {
  local file=$1 cmax=$2
  cat > "$file" <<EOF
Zero/few cycle heat conduction check

&OUTPUTS
  output_t = 0.0, 0.5
  output_dt = 0.5
/

&MATERIAL
  name = 'stuff'
  density = 4.0
  specific_heat = 0.5
  ref_temp = 2
  ref_enthalpy = 1
  conductivity = 1.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 12.0
/

&MESH
 x_axis%coarse_grid = 0.0, 1.0
 x_axis%intervals = 21
 y_axis%coarse_grid = -0.05, 0.05
 y_axis%intervals = 1
 z_axis%coarse_grid = -0.05, 0.05
 z_axis%intervals = 1
/

&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 1.0e-3
  nlk_preconditioner = 'hypre_amg'
  hypre_amg_relax_down_type = 18
  hypre_amg_relax_up_type = 18
/

&NUMERICS
  dt_init = 1.0d-5
  dt_min  = 1.0d-7
  dt_grow = 10.0
  dt_max  = 100.0
  cycle_max = $cmax
/

&THERMAL_BC
  name = 'right dirichlet'
  type = 'temperature'
  face_set_ids = 2
  temp = 5.0
/

&THERMAL_BC
  name = 'adiabatic'
  type = 'flux'
  face_set_ids = 1, 3, 4, 5, 6
  flux = 0.0
/
EOF
}

# Extract the timing summary block (from TIMING SUMMARY to end of file)
timing_block() { sed -n '/TIMING SUMMARY/,$p' "$1"; }

run_case() {
  local name=$1 cmax=$2
  local dir="$SCRATCH/$name"
  mkdir -p "$dir"
  write_deck "$dir/$name.inp" "$cmax"
  ( cd "$dir" && timeout 300 "$EXE" "$name.inp" > stdout.txt 2> stderr.txt )
  echo $? > "$dir/rc"
}

# ---- Case 1: cycle_max = 0 must terminate cleanly ----
run_case zero 0
rc=$(cat "$SCRATCH/zero/rc")
echo "cycle_max=0 run exit status: $rc"
if [[ $rc -ne 0 ]]; then
  echo "--- stdout tail ---"; tail -20 "$SCRATCH/zero/stdout.txt"
  echo "--- stderr ---"; tail -20 "$SCRATCH/zero/stderr.txt"
  fail "cycle_max=0 run did not exit with status 0"
fi
out0="$SCRATCH/zero/stdout.txt"
grep -q "TIMING SUMMARY" "$out0" || fail "cycle_max=0: no timing summary"
timing_block "$out0" | grep -Eq -- "---[[:space:]]+Total[[:space:]]*$" || fail "cycle_max=0: no Total timer in summary"
timing_block "$out0" | grep -Eq -- "---[[:space:]]+Initialization[[:space:]]*$" || fail "cycle_max=0: no Initialization timer in summary"
grep -qi "terminated normally" "$out0" || fail "cycle_max=0: run did not report normal termination"
grep -Eq "after[[:space:]]+0[[:space:]]+steps" "$out0" || fail "cycle_max=0: expected 0 steps taken"
grep -Eqi "TIMER_TREE|cannot stop" "$SCRATCH/zero/stderr.txt" "$out0" && fail "cycle_max=0: timer nesting error reported"

# ---- Case 2: cycle_max > 0 still times the main cycle ----
run_case few 3
rc=$(cat "$SCRATCH/few/rc")
echo "cycle_max=3 run exit status: $rc"
if [[ $rc -ne 0 ]]; then
  tail -20 "$SCRATCH/few/stdout.txt"; tail -20 "$SCRATCH/few/stderr.txt"
  fail "cycle_max=3 run did not exit with status 0"
fi
out3="$SCRATCH/few/stdout.txt"
grep -qi "terminated normally" "$out3" || fail "cycle_max=3: run did not report normal termination"
grep -Eq "after[[:space:]]+3[[:space:]]+steps" "$out3" || fail "cycle_max=3: expected 3 steps taken"
tb=$(timing_block "$out3")
echo "$tb" | grep -Eq -- "---[[:space:]]+Total[[:space:]]*$" || fail "cycle_max=3: no Total timer"
echo "$tb" | grep -Eq -- "---[[:space:]]+Main Cycle[[:space:]]*$" || fail "cycle_max=3: no Main Cycle timer in summary"
# Main Cycle must be a direct child of Total (2-space indent deeper than Total)
ind_total=$(echo "$tb" | grep -E -- "---[[:space:]]+Total[[:space:]]*$" | head -1 | sed -E 's/^( *).*/\1/' | awk '{print length($0)}')
ind_main=$(echo "$tb" | grep -E -- "---[[:space:]]+Main Cycle[[:space:]]*$" | head -1 | sed -E 's/^( *).*/\1/' | awk '{print length($0)}')
[[ "$ind_main" -gt "$ind_total" ]] || fail "cycle_max=3: Main Cycle not nested under Total"

echo PASS
exit 0
