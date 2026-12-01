#!/bin/bash
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f $SRC/CMakeLists.txt && -f $SRC/truchas/CMakeLists.txt ]]; then SRC=$SRC/truchas; fi
[[ -f $SRC/CMakeLists.txt ]] || fail "no Truchas tree at $SRC"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT


# ---------------------------------------------------------------- source copy
rsync -a --exclude .git "$SRC"/ "$SCRATCH/src"/ || fail "copy failed"

# Compatibility shims for the container's newer TPLs (unrelated to the task).
python3 - "$SCRATCH/src" <<'PY' || fail "compat shim failed"
import os, re, sys
root = sys.argv[1]
for d, _, fs in os.walk(os.path.join(root, 'src')):
    for f in fs:
        if not f.endswith('.F90'): continue
        p = os.path.join(d, f)
        s = open(p, errors='replace').read()
        t = re.sub(r'\b(params|plist)%name\(\)', r'\1%path()', s)
        if f == 'algebraic_turb_model_type.F90':
            t = re.sub(r"(params%get\('[^']*',\s*this%\w+,\s*)(?!default)([0-9.]+_r8\))", r"\1default=\2", t)
        if t != s: open(p, 'w').write(t)
p = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(p):
    s = open(p).read()
    if 'HYPRE_Initialize' not in s:
        s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD',
                      '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
        s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD',
                      '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
        open(p, 'w').write(s)
PY

# ---------------------------------------------------------------- Chaco
if true; then
  CSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d $CSRC ]] || fail "no Chaco library or source available"
  mkdir -p "$SCRATCH/chaco/obj" "$SCRATCH/chaco/lib"
  ( cd "$SCRATCH/chaco/obj"
    for f in $(find "$CSRC" -name '*.c' ! -path '*/main/main.c'); do
      o=$(echo "${f#$CSRC/}" | sed 's|/|_|g; s|\.c$|.o|')
      gcc-11 -O2 -fPIC -w -I"$CSRC/main" -I"$CSRC/util" -c "$f" -o "$o" || exit 1
      objcopy --redefine-sym interface=chaco_interface_int "$o" || exit 1
    done
    cat > zz_shim.c <<'C'
#include <stdlib.h>
extern int FREE_GRAPH;
extern int chaco_interface_int(int, int*, int*, int*, float*, float*, float*, float*,
  char*, char*, int*, int, int, int*, double*, int, int, int, int, int, double, long);
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts,
  float *x, float *y, float *z, char *oan, char *ofn, short *assignment,
  int architecture, int ndims_tot, int mesh_dims[3], double *goal,
  int global_method, int local_method, int rqi_flag, int vmax, int ndims,
  double eigtol, long seed)
{
  int i, ierr;
  int *a = (int*) malloc(sizeof(int) * (nvtxs > 0 ? nvtxs : 1));
  FREE_GRAPH = 0;
  for (i = 0; i < nvtxs; i++) a[i] = assignment[i];
  ierr = chaco_interface_int(nvtxs, start, adjacency, vwgts, ewgts, x, y, z, oan, ofn, a,
    architecture, ndims_tot, mesh_dims, goal, global_method, local_method, rqi_flag,
    vmax, ndims, eigtol, seed);
  for (i = 0; i < nvtxs; i++) assignment[i] = (short) a[i];
  free(a);
  return ierr;
}
C
    gcc-11 -O2 -fPIC -c zz_shim.c -o zz_shim.o && ar rcs ../lib/libchaco.a *.o
  ) > "$SCRATCH/chaco.log" 2>&1 || { tail -20 "$SCRATCH/chaco.log" >&2; fail "chaco build failed"; }
  export CHACO_ROOT=$SCRATCH/chaco
fi

# ---------------------------------------------------------------- build
export TRUCHAS_SOURCE_DIR=$SCRATCH/src
export TRUCHAS_BUILD_DIR=$SCRATCH/build
export TRUCHAS_INSTALL_DIR=$SCRATCH/install
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A6 'Error' "$SCRATCH/build.log" | head -60 >&2; fail "build failed"; }
EXE=$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1)
[[ -x $EXE ]] || fail "truchas executable not found"
MPIEXEC=$(sed -n 's/^MPIEXEC_EXECUTABLE:FILEPATH=//p' "$TRUCHAS_BUILD_DIR/CMakeCache.txt")
[[ -x ${MPIEXEC:-} ]] || MPIEXEC=$(command -v mpiexec)

# ---------------------------------------------------------------- decks
RUN=$SCRATCH/run; mkdir -p "$RUN"

# $1 = deck name, $2 = power lines in TOOLHEAD, $3 = extra namelists (FUNCTION), placed after TOOLHEAD
mkdeck() {
cat > "$RUN/$1.inp" <<INP
&MESH
  x_axis%coarse_grid = -1.0, 1.0
  y_axis%coarse_grid = -1.0, 1.0
  z_axis%coarse_grid = -1.0, 1.0
  x_axis%intervals   = 16
  y_axis%intervals   = 16
  z_axis%intervals   = 16
  rotation_angles = 45., 0., 0.
/
&OUTPUTS
  Output_T  = 0.0, 0.1
  Output_Dt = 100.0
/
&NUMERICS
  dt_init = 1.0e-3
  dt_grow = 1.05
  dt_min  = 1.0e-6
/
&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/
&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-2
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-2
  nlk_tol = 0.01
  max_nlk_itr = 5
  pc_amg_cycles = 2
  nlk_preconditioner = 'hypre_amg'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 300.0
/
&TOOLHEAD
  name = 'default'
  toolpath = 'laser'
  laser_type = 'gaussian'
  laser_time_const = 0.01e-3
  laser_absorp = 1.0
$2
  laser_sigma = 0.2
  laser_direction = 0,0,-1
/
$3
&TOOLPATH
  name = 'laser'
  start_coord = 0.0, 0.0, 0.0
  command_string = '[["setflag",0],["dwell",10.0]]'
/
&VFUNCTION
  name = 'laser'
  type = 'toolhead-laser'
  toolhead = 'default'
/
&THERMAL_BC
  name = 'laser'
  face_set_ids = 4, 6
  type = 'oriented-flux'
  vflux_func = 'laser'
/
&THERMAL_BC
  name = 'adiabatic-sides'
  face_set_ids = 1, 2, 3, 5
  type = 'flux'
  flux = 0.0
/
&MATERIAL
  name = 'stuff'
  density = 1.
  specific_heat = 1.
  conductivity = 1.
/
INP
}

FUNC_RAMP="&FUNCTION
  name = 'ramp'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 0.05, 0.075, 0.1
  tabular_data(2,:) = 0.0, 0.0, 5.0, 5.0
/"
FUNC_CONST="&FUNCTION
  name = 'five'
  type = 'polynomial'
  poly_coefficients = 5.0
  poly_exponents(:,1) = 0
/"
FUNC_LIN="&FUNCTION
  name = 'lin'
  type = 'polynomial'
  poly_coefficients = 40.0, 2.0
  poly_exponents(:,1) = 1
  poly_exponents(:,2) = 0
/"

mkdeck const     "  laser_power = 5.0"            ""
mkdeck fconst    "  laser_power_func = 'five'"    "$FUNC_CONST"
mkdeck ramp      "  laser_power_func = 'ramp'"    "$FUNC_RAMP"
mkdeck lin       "  laser_power_func = 'lin'"     "$FUNC_LIN"
mkdeck both      "  laser_power = 5.0
  laser_power_func = 'ramp'"                      "$FUNC_RAMP"
mkdeck unknown   "  laser_power_func = 'nosuchfunc'" "$FUNC_RAMP"
mkdeck neither   ""                               "$FUNC_RAMP"

runcase() { # name nprocs -> exit status
  ( cd "$RUN" && timeout 300 "$MPIEXEC" -n "$2" "$EXE" -o:"$RUN/$1_output" -f "$RUN/$1.inp" ) \
    > "$RUN/$1.out" 2>&1
}

for c in const fconst ramp lin; do
  if ! runcase $c 4; then
    tail -40 "$RUN/$c.out" >&2
    fail "case '$c' did not run successfully"
  fi
  [[ -f $RUN/${c}_output/$c.h5 ]] || fail "case '$c' produced no output"
done

for c in both unknown neither; do
  if runcase $c 1; then
    fail "case '$c' should have been rejected as a fatal input error but ran successfully"
  fi
  if [[ -f $RUN/${c}_output/$c.h5 ]] && python3 - "$RUN/${c}_output/$c.h5" <<'PY'
import h5py, sys
f = h5py.File(sys.argv[1], 'r')
try:
    n = len(f["Simulations/MAIN/Series Data"])
except KeyError:
    n = 0
sys.exit(0 if n >= 2 else 1)
PY
  then fail "case '$c' ran the simulation instead of failing during input processing"; fi
done

# ---------------------------------------------------------------- compare
python3 - "$RUN" <<'PY' || fail "field comparison failed"
import sys, h5py, numpy as np
run = sys.argv[1]
def temp(case):
    f = h5py.File(f"{run}/{case}_output/{case}.h5", "r")
    cm = f["Simulations/MAIN/Non-series Data/CELLMAP"][:] - 1
    sd = f["Simulations/MAIN/Series Data"]
    n = len(sd)
    s = sd[f"Series {n}"]
    t = float(s.attrs["time"])
    T = np.empty(cm.size); T[cm] = np.array(s["Z_TEMP"])
    return t, T

def stats(T):
    d = T - 300.0
    return np.array([d.sum(), np.sqrt((d*d).sum()), d.max(), T.min(),
                     d[np.argsort(T)[-50:]].sum()])

EXPECT = {
  'const': [254.3029460731397, 16.763697857491746, 4.141432695560525, 300.00000006505485, 96.73283452926546],
  'ramp':  [95.97033513064042, 9.261002602024853, 2.889368256261264, 300.00000000001654, 54.83319603919466],
  'lin':   [204.12621957229254, 14.951097293010523, 4.031543376538593, 300.0000000220944, 87.53636339082732],
}
ok = True
res = {}
for c in ['const', 'fconst', 'ramp', 'lin']:
    t, T = temp(c)
    res[c] = T
    if abs(t - 0.1) > 1e-9:
        print(f"{c}: final time {t} != 0.1"); ok = False
    print(c, "stats:", repr(list(stats(T))))

if np.max(np.abs(res['fconst'] - res['const']) / res['const']) > 1e-8:
    print("constant-valued power function does not reproduce constant laser_power"); ok = False

for c, ref in EXPECT.items():
    if ref is None: continue
    s = stats(res[c]); ref = np.array(ref)
    rel = np.abs(s - ref) / np.maximum(np.abs(ref), 1e-12)
    if np.any(rel > 1e-5):
        print(f"{c}: mismatch vs expected; got {list(s)} expected {list(ref)}"); ok = False
    else:
        print(f"{c}: OK (max rel dev {rel.max():.2e})")
sys.exit(0 if ok else 1)
PY

echo PASS
