#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "ERROR: $*"; echo FAIL; exit 1; }

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { tail -80 "$SCRATCH/build.log"; fail "build failed"; }

EXE="$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE="$(find "$TRUCHAS_BUILD_DIR/src/truchas" -maxdepth 1 -type f -name 't-*' -perm -u+x | head -1)"
fi
[[ -n "$EXE" && -x "$EXE" ]] || fail "truchas executable not found"

CASE="$SCRATCH/case"
mkdir -p "$CASE"

# ---- deck generator ----
write_deck() { # $1=file $2=traction $3=model(power|mts)
  cat > "$1" <<DECK
&MESH
  x_axis%coarse_grid = 0.0, 1.0
  y_axis%coarse_grid = 0.0, 0.05
  z_axis%coarse_grid = 0.0, 0.05
  x_axis%intervals   = 20
  y_axis%intervals   = 1
  z_axis%intervals   = 1
  rotation_angles = 45, 45, 45
/
&OUTPUTS
  output_t = 0.0, 0.5
  output_dt = 0.1
/
&NUMERICS
  dt_constant = 1e-1
/
&PHYSICS
  materials = 'stuff'
  solid_mechanics = .true.
/
&SOLID_MECHANICS /
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 100
/
&SOLID_MECHANICS_BC
  name = 'symmetry'
  face_set_ids = 1, 3, 4, 5, 6
  type = 'displacement-n'
  displacement = 0
/
&SOLID_MECHANICS_BC
  name = 'traction'
  face_set_ids = 2
  type = 'traction-n'
  traction = $2
/
&MATERIAL
  name = 'stuff'
  density = 1e3
  tm_ref_density = 1e3
  tm_ref_temp = 100.0
  tm_linear_cte = 0
  tm_lame1 = 2e9
  tm_lame2 = 1e9
/
DECK
  if [[ "$3" == power ]]; then
    cat >> "$1" <<'DECK'
&VISCOPLASTIC_MODEL
  phase = 'stuff'
  model = 'power law'
  pwr_law_a = 1e-12
  pwr_law_n = 0.5
  pwr_law_q = 0
  pwr_law_r = 1
/
DECK
  else
    cat >> "$1" <<'DECK'
&VISCOPLASTIC_MODEL
  phase = 'stuff'
  model = 'MTS'
  MTS_k = 1.38e-23
  MTS_mu_0 = 28.815e9
  MTS_sig_a = 10.0e6
  MTS_d = 3.440e9
  MTS_temp_0 = 215.0
  MTS_b = 2.86e-10
  MTS_edot_0i = 1.0e7
  MTS_g_0i = 3.6
  MTS_q_i = 1.5
  MTS_p_i = 0.5
  MTS_sig_i = 107.2e6
/
DECK
  fi
}

write_deck "$CASE/zpow.inp" 0 power
write_deck "$CASE/zmts.inp" 0 mts

run_case() { # $1=name $2=nprocs
  ( cd "$CASE" && timeout 300 mpiexec --oversubscribe -n "$2" "$EXE" -o:"$CASE/$1_np$2" -f "$CASE/$1.inp" ) \
     > "$CASE/$1_np$2.stdout" 2>&1 || { tail -30 "$CASE/$1_np$2.stdout"; fail "truchas run $1 on $2 ranks did not terminate normally"; }
  [[ -f "$CASE/$1_np$2/$1.h5" ]] || fail "no h5 output for $1 on $2 ranks"
}

run_case zpow 1
run_case zpow 4
run_case zmts 1

cat > "$SCRATCH/check.py" <<'PY'
import sys, h5py, numpy as np
case = sys.argv[1]
nfail = 0

def series(path):
    f = h5py.File(path, 'r')
    sim = f['Simulations'][list(f['Simulations'].keys())[0]]
    ser = sim['Series Data']
    out = []
    for k in ser.keys():
        g = ser[k]
        t = float(g.attrs['time'])
        out.append((t, g))
    out.sort(key=lambda x: x[0])
    return f, out

def check_zero(path):
    global nfail
    f, ss = series(path)
    if len(ss) < 6:
        print(path, "too few series", len(ss)); nfail += 1
    for t, g in ss:
        for name in ('epsdot', 'e_plastic'):
            if name not in g:
                print(path, "missing field", name); nfail += 1; continue
            a = np.asarray(g[name][...])
            if not np.all(np.isfinite(a)) or np.max(np.abs(a)) != 0.0:
                print(path, "t=%g" % t, name, "not identically zero: max", np.max(np.abs(a))); nfail += 1
    print(path, "zero-stress checks done")

d = sys.argv[1]
check_zero(d + "/zpow_np1/zpow.h5")
check_zero(d + "/zpow_np4/zpow.h5")
check_zero(d + "/zmts_np1/zmts.h5")
print("nfail =", nfail)
sys.exit(1 if nfail else 0)
PY
python3 "$SCRATCH/check.py" "$CASE" || fail "field checks failed"

# Existing viscoplastic regression tests (non-zero stress) must still pass.
SEL='^(viscoplastic-ring|viscoplastic-1d)$'
LIST="$(/opt/truchas-tools/test-truchas.sh -R "$SEL" -N 2>&1 || true)"
echo "$LIST" | grep -q 'Total Tests: 2' || { echo "$LIST"; fail "viscoplastic regression tests not found"; }
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R "$SEL" > "$SCRATCH/ctest.log" 2>&1 || { tail -60 "$SCRATCH/ctest.log"; fail "viscoplastic regression tests failed"; }

echo PASS
