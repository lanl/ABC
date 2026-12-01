#!/bin/bash
# Hidden verifier: dT/dt visualization output must be the per-cycle
# temperature rate, and the physics must be unchanged.
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

# Locate the Truchas source tree.
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC0="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC0="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi

# Work on a private copy so compatibility shims never touch the solver's tree.
SRC="$SCRATCH/src"
mkdir -p "$SRC"
tar -C "$SRC0" --exclude=.git -cf - . | tar -C "$SRC" -xf -

# Compatibility shims for the newer Petaca installed in the image
# (unrelated to the task; idempotent).
grep -rlE '\b(params|plist)%name\(\)' "$SRC/src" --include='*.F90' 2>/dev/null \
  | xargs -r sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g'
f="$SRC/src/truchas/flow/algebraic_turb_model_type.F90"
[[ -f "$f" ]] && sed -i -E "s/(params%get\('(cmu|ke fraction)', *this%[a-z_]+), *([0-9.]+_r8)\)/\1, default=\3)/" "$f"
f="$SRC/src/tools/RadE/patching/re_patch_type.F90"
[[ -f "$f" ]] && sed -i "s/params%set_name(/params%set_path(/" "$f"

# Chaco library (missing from the TPL prefix in some images): build privately if needed.
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if [[ ! -f "$TPL/lib/libchaco.a" && ! -f "$TPL/lib/libchaco.so" && -z "${CHACO_ROOT:-}" ]]; then
  CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d "$CHACO_SRC" ]] || fail "Chaco not available"
  CC=gcc-11; command -v "$CC" >/dev/null 2>&1 || CC=gcc
  mkdir -p "$SCRATCH/chaco/obj" "$SCRATCH/chaco/lib"
  ( cd "$CHACO_SRC"
    for d in */; do
      [[ -f "$d/CMakeLists.txt" ]] || continue
      for s in $(grep -o '[A-Za-z0-9_]*\.c' "$d/CMakeLists.txt"); do echo "$d$s"; done
    done ) > "$SCRATCH/chaco/list"
  ( cd "$CHACO_SRC" && xargs -P "$(getconf _NPROCESSORS_ONLN)" -I{} sh -c \
      "$CC"' -O2 -fPIC -w -Imain -Iutil -c {} -o '"$SCRATCH"'/chaco/obj/$(echo {} | tr / _).o' \
      < "$SCRATCH/chaco/list" ) || fail "Chaco build failed"
  ar rcs "$SCRATCH/chaco/lib/libchaco.a" "$SCRATCH"/chaco/obj/*.o
  export CHACO_ROOT="$SCRATCH/chaco"
fi

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -A8 '^FAILED' "$SCRATCH/build.log" | head -60 >&2; fail "build failed"; }

EXE="$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE="$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1 || true)"
fi
[[ -x "$EXE" ]] || fail "truchas executable not found"

RUN="$SCRATCH/run"
mkdir -p "$RUN"
cat > "$RUN/dtdt.inp" <<'DECK'
DT/DT OUTPUT CHECK: 1-D transient conduction, constant time step, output every cycle

&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 10
  y_axis%coarse_grid = 0.0, 0.1
  y_axis%intervals   = 1
  z_axis%coarse_grid = 0.0, 0.1
  z_axis%intervals   = 1
/

&OUTPUTS
  output_t = 0.0, 0.1
  output_dt = 0.01
/

&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-2
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-2
  nlk_tol            = 0.01
  nlk_preconditioner = 'ssor'
/

&NUMERICS
  dt_constant = 0.01
/

&THERMAL_BC
  name = 'hot end'
  type = 'temperature'
  face_set_ids = 1
  temp = 3.0
/

&THERMAL_BC
  name = 'insulated'
  type = 'flux'
  face_set_ids = 2, 3, 4, 5, 6
  flux = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 1.0
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  specific_heat = 1.0
  conductivity = 0.1
/
DECK

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
( cd "$RUN" && timeout 300 mpiexec -n 1 "$EXE" -o:out dtdt.inp > run.log 2>&1 ) \
  || { tail -30 "$RUN/run.log" >&2; fail "truchas run failed"; }
[[ -f "$RUN/out/dtdt.h5" ]] || fail "no HDF5 output produced"

python3 - "$RUN/out/dtdt.h5" <<'PY' || fail "dT/dt checks failed"
import sys
import h5py
import numpy as np

GOLD_T = {
 3: [1.5635511492062184, 1.1351023235793538, 1.0317662057327968, 1.0073557130590034, 1.0016822702582555, 1.0003807994944187, 1.0000854531743852, 1.0000190421667587, 1.0000042559330653, 1.0000011295859663],
 6: [1.9206046911237997, 1.280456765510282, 1.0807143134879371, 1.0223056908019332, 1.0059776426789984, 1.0015634780945837, 1.000400928723505, 1.0001012006133603, 1.0000255073002222, 1.0000076794123618],
 9: [2.1512892347080417, 1.4186946895262655, 1.139999155931714, 1.0441481977197447, 1.0133252970176747, 1.0038862810493567, 1.0011024031325895, 1.0003058988563072, 1.0000845462532968, 1.0000280278091027],
}
DT = 0.01

f = h5py.File(sys.argv[1], "r")
sim = f["Simulations/MAIN"]
cellmap = sim["Non-series Data/CELLMAP"][:]
order = np.argsort(cellmap)
sd = sim["Series Data"]

series = {}
for name in sd:
    g = sd[name]
    cyc = int(g.attrs["cycle"])
    if "Z_TEMP" not in g or "dTdt" not in g:
        print("series %s missing Z_TEMP or dTdt" % name); sys.exit(1)
    T = g["Z_TEMP"][:][order]
    R = np.asarray(g["dTdt"][:]).reshape(-1)[order]
    series[cyc] = (T, R, float(g.attrs["time step"]))

ok = True

# 1. Physics unchanged.
for c, ref in GOLD_T.items():
    if c not in series:
        print("missing output for cycle", c); ok = False; continue
    T = series[c][0]
    err = np.max(np.abs(T - np.array(ref)) / np.abs(np.array(ref)))
    print("cycle %d temperature max rel err vs reference: %.3e" % (c, err))
    if err > 1e-6: ok = False

# 2. Initial output: zero rate.
if 0 in series:
    r0 = np.max(np.abs(series[0][1]))
    print("cycle 0 max |dTdt| = %.3e" % r0)
    if r0 > 1e-10: ok = False
else:
    print("missing initial output"); ok = False

# 3. Per-cycle finite difference for consecutive-cycle outputs.
npairs = 0
for c in sorted(series):
    if c - 1 in series and c >= 1:
        T1, R1, _ = series[c]
        T0 = series[c - 1][0]
        fd = (T1 - T0) / DT
        scale = np.max(np.abs(fd))
        if scale < 1e-3:
            print("cycle %d: temperature not changing?" % c); ok = False; continue
        err = np.max(np.abs(R1 - fd)) / scale
        print("cycle %d: max|dTdt|=%.4e  max|fd|=%.4e  rel err=%.3e" % (c, np.max(np.abs(R1)), scale, err))
        if not np.all(np.isfinite(R1)) or err > 1e-6: ok = False
        npairs += 1
if npairs < 5:
    print("too few consecutive-cycle outputs:", npairs); ok = False

sys.exit(0 if ok else 1)
PY

echo PASS
