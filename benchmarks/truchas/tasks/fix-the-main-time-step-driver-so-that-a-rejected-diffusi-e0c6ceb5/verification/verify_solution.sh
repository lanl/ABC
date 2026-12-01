#!/bin/bash
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || {
  if [[ -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; else fail "no Truchas tree at $SRC"; fi
}

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

# ---------------------------------------------------------------------------
# Copy the tree and apply environment-compatibility shims (unrelated to the task)
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
( cd "$SRC" && tar --exclude=.git -cf - . ) | ( cd "$TREE" && tar -xf - ) || fail "copy failed"

# petaca in /opt/truchas-tpl has path()/set_path() instead of name()/set_name()
grep -rlE '\b(params|plist)%name\(\)' "$TREE/src" 2>/dev/null | xargs -r sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g'
grep -rl 'params%set_name(' "$TREE/src" 2>/dev/null | xargs -r sed -i 's/params%set_name(/params%set_path(/g'
ATM="$TREE/src/truchas/flow/algebraic_turb_model_type.F90"
[[ -f "$ATM" ]] && sed -i -E "s/(call params%get\('[^']*', this%[a-z_]*), ([0-9.]+_r8\))/\1, default=\2/" "$ATM"
# newer hypre requires HYPRE_Initialize before object creation
HX="$TREE/src/truchas/solver/hypre_ext.c"
if [[ -f "$HX" ]] && ! grep -q 'HYPRE_Initialize' "$HX"; then
  python3 - "$HX" <<'EOF'
import sys
p=sys.argv[1]; s=open(p).read()
for k in ('HYPRE_IJMatrixCreate(MPI_COMM_WORLD','HYPRE_IJVectorCreate(MPI_COMM_WORLD'):
    s=s.replace('  ierr = '+k, '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = '+k, 1)
open(p,'w').write(s)
EOF
fi

# Chaco library (needed by configure); build privately if the TPL prefix lacks it
if [[ ! -f "$TPL/lib/libchaco.so" && ! -f "$TPL/lib/libchaco.a" ]]; then
  CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d "$CHACO_SRC" ]] || fail "Chaco not available"
  mkdir -p "$SCRATCH/chaco/lib" "$SCRATCH/chaco/obj"
  i=0
  while IFS= read -r f; do
    i=$((i+1))
    ( cd "$CHACO_SRC" && gcc-11 -O2 -fPIC -w -Imain -Iutil -c "$f" -o "$SCRATCH/chaco/obj/o$i.o" ) &
    if (( i % 32 == 0 )); then wait; fi
  done < <(cd "$CHACO_SRC" && find . -name '*.c' ! -name main.c | sort)
  wait
  gcc-11 -shared -o "$SCRATCH/chaco/lib/libchaco.so" "$SCRATCH/chaco/obj"/o*.o -lm || fail "chaco build failed"
  export CHACO_ROOT="$SCRATCH/chaco"
fi

# ---------------------------------------------------------------------------
# Configure and build
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 || { grep -B5 -A5 'Error' "$SCRATCH/build.log" | head -60; fail "build failed"; }

EXE="$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1)"
[[ -x "$EXE" ]] || fail "truchas executable not found"

# ---------------------------------------------------------------------------
# Test decks: 1-D two-fluid inflow with heat transfer; diffusion solver is
# configured so that it rejects steps and the driver retries.
# ---------------------------------------------------------------------------
make_deck() { # $1 = file, $2 = velocity
cat > "$1" <<EOF
&MESH
  x_axis%coarse_grid = 0.0, 4.0
  x_axis%intervals   = 16
  y_axis%coarse_grid = 0.0, 0.25
  y_axis%intervals   = 1
  z_axis%coarse_grid = 0.0, 0.25
  z_axis%intervals   = 1
/
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&PHYSICS
  materials = 'water', 'oil'
  flow = .true.
  heat_transport = .true.
/
&NUMERICS
  dt_init = 0.01
  dt_grow = 1.5
  dt_min  = 1.0e-6
  dt_max  = 1.0
/
&FLOW
  inviscid = t
  courant_number = 0.25
  vol_track_subcycles = 2
/
&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/
&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  type = 'velocity'
  velocity = $2, 0.0, 0.0
  inflow_material = 'oil'
  inflow_temperature = 2.0
/
&FLOW_BC
  name = 'outlet'
  face_set_ids = 2
  type = 'pressure'
  pressure = 0.0
/
&FLOW_BC
  name = 'sides'
  face_set_ids = 3,4,5,6
  type = 'free-slip'
/
&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-5
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-5
  nlk_tol = 1e-3
  max_nlk_itr = 5
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/
&THERMAL_BC
  name = 'all'
  face_set_ids = 1,2,3,4,5,6
  type = 'flux'
  flux = 0.0
/
&BODY
  surface_name = 'background'
  material_name = 'water'
  velocity = $2, 0.0, 0.0
  temperature = 1.0
/
&MATERIAL
  name = 'water'
  is_fluid = T
  density = 1.0
  specific_heat = 1.0
  conductivity = 1e-2
/
&MATERIAL
  name = 'oil'
  is_fluid = T
  density = 1.0
  specific_heat = 1.0
  conductivity = 1e-2
/
EOF
}

overall=0
for vel in 0.7 1.0; do
  RUN="$SCRATCH/run_$vel"
  mkdir -p "$RUN"
  make_deck "$RUN/deck.inp" "$vel"
  ( cd "$RUN" && timeout 600 mpiexec -n 1 "$EXE" -o:out deck.inp > run.log 2>&1 )
  rc=$?
  if [[ $rc -ne 0 ]]; then
    tail -30 "$RUN/run.log"
    echo "verify: truchas run (v=$vel) failed rc=$rc"; overall=1; continue
  fi
  nretry=$(grep -ci 'retrying with reduced step size' "$RUN/run.log" || true)
  echo "verify: v=$vel diffusion-solver retries: $nretry"
  if [[ "${nretry:-0}" -lt 1 ]]; then
    echo "verify: v=$vel no diffusion-solver step retries occurred; retry path not exercised"; overall=1; continue
  fi
  python3 - "$RUN/out/deck.h5" "$vel" <<'EOF' || overall=1
import sys, h5py, numpy as np
fname, vel = sys.argv[1], float(sys.argv[2])
h = h5py.File(fname, 'r')
sd = h['Simulations/MAIN/Series Data']
last = None; tlast = -1.0
for k in sd:
    t = float(np.ravel(sd[k].attrs['time'])[0])
    if t > tlast: tlast, last = t, sd[k]
if abs(tlast - 2.0) > 1e-9:
    print("verify: final output time %g != 2" % tlast); sys.exit(1)
vof = np.asarray(last['VOF'][()], dtype=float)
ncell, ncol = vof.shape
# cell ordering by x-centroid
conn = h['Meshes/DEFAULT/Element Connectivity'][()]
xyz = h['Meshes/DEFAULT/Nodal Coordinates'][()]
cellmap = h['Simulations/MAIN/Non-series Data/CELLMAP'][()] if 'CELLMAP' in h['Simulations/MAIN/Non-series Data'] else None
xc = np.array([xyz[np.asarray(c)-1, 0].mean() for c in conn])
order = np.argsort(xc)
vof = vof[order, :]
ok = True
if np.max(np.abs(vof.sum(axis=1) - 1.0)) > 1e-8:
    print("verify: volume fractions do not sum to 1"); ok = False
cellvol = 0.25**3
oil_cells = vel * 2.0 * 0.0625 / cellvol       # inflowed oil volume in cells
sums = vof.sum(axis=0)
# identify the oil column as the one fed from the left end
oil_col = int(np.argmax(vof[0, :]))
oil = vof[:, oil_col]
print("verify: v=%g oil volume (cells) = %.10f expected %.10f" % (vel, sums[oil_col], oil_cells))
if abs(sums[oil_col] - oil_cells) > 1e-6:
    print("verify: oil volume not conserved"); ok = False
expect = np.clip(oil_cells - np.arange(ncell), 0.0, 1.0)
err = np.max(np.abs(oil - expect))
print("verify: v=%g max |oil vof - exact profile| = %.3e" % (vel, err))
if err > 1e-6:
    print("verify: oil volume-fraction profile wrong:", np.round(oil, 6)); ok = False
temp = np.asarray(last['Z_TEMP'][()], dtype=float)[order]
if not np.all(np.isfinite(temp)) or temp.min() < 1.0 - 1e-6 or temp.max() > 2.0 + 1e-6:
    print("verify: temperature out of physical bounds"); ok = False
sys.exit(0 if ok else 1)
EOF
done

[[ $overall -eq 0 ]] || fail "behavioural check failed"
echo PASS
exit 0
