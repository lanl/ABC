#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { tail -80 "$SCRATCH/build.log"; fail "build failed"; }

# Non-regression: the shipped serial drag-1d regression test must still pass.
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R '^drag-1d$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -60 "$SCRATCH/ctest.log"; fail "serial drag-1d regression test failed"; }
grep -q "1 tests passed\|100% tests passed" "$SCRATCH/ctest.log" \
  || { cat "$SCRATCH/ctest.log"; fail "drag-1d test not found/run"; }

mkdir -p "$SCRATCH/run"
cat > "$SCRATCH/run/base.inp" <<'DECKEOF'
1D PRESSURE-DRIVEN FLOW WITH MUSHY-ZONE POROUS MEDIA DRAG
---------------------------------------------------------

X-directed flow in a 20 x 1 x 1 channel with high pressure at the left end and
low pressure at the right end. Free slip BC on sides of the channel. There are
multiple zones across the channel in the y-direction but only a single zone in
the z-direction, allowing all cells to be initialized with a 50-50 fluid-solid
fraction. The fluid starts at rest and maintains a spatially uniform x-directed
velocity. The x-component u is given by

  u(t) = (-p_x/(\mu D(f_l))) (1 - \exp(-\mu D(f_l) t/\rho)),

  D(f_l) = D_0 (1 - f_l)^2 / f_l^3,

where $\mu$ is the viscosity, $f_l$ the liquid volume fraction, $D_0$ the drag
coefficient, $p_x$ the pressure gradient, and $\rho$ the fluid density. For the
current setup

  u(t) = 1.5 (1 - \exp(-2t)).

At steady state

  u = - (1/D(f_l)) p_x / \mu,

which corresponds to Darcy flow with permeability $K = 1/D$ given by the
Carman-Kozeny relation.

This problem uses a fixed time step of 2**-6 and the 2nd order trapezoid rule
for integrating the drag term (drag_implicitness = 0.5).

This input file can also be used (and has been) to establish 1st order
convergence when using fully implicit discretization (drag_implicitness = 1)
and 2nd order convergence when using the trapezoid rule.

&MESH
  x_axis%coarse_grid = 0.0, 20.0
  x_axis%intervals   = 20
  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals   = 5
  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals   = 1
/

&OUTPUTS
  output_t = 0.0, 1.0, 2.0
  output_dt = 1.0, 1.0
/

&PROBE
  coord = 15.0, 0.5, 0.5
  data = 'velocity'
  data_file = 'vel.dat'
/

&PHYSICS
  flow = T
  materials = 'solid', 'liquid'
/

&NUMERICS
  dt_constant = 0.015625
  !dt_grow = 1.2
  !dt_max = 10.0
  !dt_min = 1e-06
/

&FLOW
  courant_number= 0.25
  viscous_implicitness = 0.5
  porous_drag = T
  drag_coef = 1e6
  drag_implicitness = 0.5
/

&FLOW_PRESSURE_SOLVER
  abs_tol = 1e-10
  rel_tol = 0.0
  max_ds_iter = 500
  max_amg_iter = 20
/

&FLOW_VISCOUS_SOLVER
  abs_tol = 0.0
  rel_tol = 1e-9
  max_ds_iter = 100
  max_amg_iter = 10
/

&FLOW_BC
 name = 'left end'
 face_set_ids = 1
 type = 'pressure'
 pressure = 60000
 inflow_material = 'liquid'
/

&FLOW_BC
  name = 'right end'
  face_set_ids = 2
  type = 'pressure'
  pressure = 0.0
/

&BODY
  surface_name = 'plane'
  axis = 'z'
  translation_pt = 0.0, 0.0, 0.5
  material_name = 'solid'
  velocity = 0.0, 0.0, 0.0
  temperature = 0.0
/

&BODY
  surface_name = 'background'
  material_name = 'liquid'
  velocity = 0.0, 0.0, 0.0
  temperature = 0.0
/

&MATERIAL
  name = 'liquid'
  is_fluid = T
  density = 1e3
  viscosity = 1e-3
/

&MATERIAL
  name = 'solid'
  density = 1
/
DECKEOF

cat > "$SCRATCH/check.py" <<'PYEOF'
import sys, os, re, math
import numpy as np
sys.path.insert(0, os.path.join(os.environ["TRUCHAS_BUILD_DIR"], "src", "python"))
import truchas
from truchas.TruchasEnvironment import TruchasEnvironment
from truchas.TruchasConfigBuild import TruchasConfig

rundir = sys.argv[1]
base = open(os.path.join(rundir, "base.inp")).read()

def variant(name, porous_drag, drag_coef):
    txt = base
    txt = re.sub(r"(?im)^\s*porous_drag\s*=.*$", "  porous_drag = %s" % porous_drag, txt)
    txt = re.sub(r"(?im)^\s*drag_coef\s*=.*$", "  drag_coef = %s" % drag_coef, txt)
    with open(os.path.join(rundir, name + ".inp"), "w") as f:
        f.write(txt)
    return name + ".inp"

tenv = TruchasEnvironment(TruchasConfig.mpiexec, TruchasConfig.truchas_executable,
                          rundir, TruchasConfig.write_restart_executable,
                          rundir, True)

def run(np_, inp):
    try:
        _, out = tenv.truchas(np_, inp, output_dir="%s_np%d_output" % (inp[:-4], np_))
    except BaseException as e:
        print("run failed: np=%d %s: %r" % (np_, inp, e))
        return None
    return out

nfail = 0
def check(cond, msg):
    global nfail
    print(("ok   " if cond else "FAIL ") + msg)
    if not cond:
        nfail += 1

def vel(out, sid):
    v = np.asarray(out.field(sid, "Z_VC"))
    # sort by cell centroid-independent quantity: values are spatially uniform
    return v

# 1. Original deck on several rank counts vs closed form u(t)=1.5(1-exp(-2t))
for np_ in (2, 4):
    out = run(np_, "base.inp")
    if out is None:
        check(False, "base deck runs on %d ranks" % np_); continue
    for sid, tol in ((2, 4e-5), (3, 1e-5)):
        t = out.time(sid)
        uex = 1.5*(1 - math.exp(-2*t))
        v = vel(out, sid)
        err = np.max(np.abs(v[:, 0] - uex))
        check(err <= tol, "np=%d t=%g x-vel max err %.3e (tol %g, exact %.6f)" % (np_, t, err, tol, uex))
        check(np.max(np.abs(v[:, 1:])) <= 1e-12, "np=%d t=%g transverse velocity ~0" % (np_, t))

# 2. Modified drag coefficient: u(t) = 0.75(1-exp(-4t)); parallel must match serial
inp = variant("coef2", "T", "2e6")
o1 = run(1, inp); o4 = run(4, inp)
if o1 is None or o4 is None:
    check(False, "coef2 deck runs on 1 and 4 ranks")
else:
    for sid in (2, 3):
        t = o4.time(sid)
        uex = 0.75*(1 - math.exp(-4*t))
        v1 = vel(o1, sid)[:, 0]; v4 = vel(o4, sid)[:, 0]
        err = np.max(np.abs(v4 - uex))
        check(err <= 2e-4, "coef2 np=4 t=%g x-vel max err %.3e vs exact %.6f" % (t, err, uex))
        d = abs(np.mean(v4) - np.mean(v1))
        check(d <= 1e-8*max(1.0, abs(np.mean(v1))), "coef2 np=4 vs np=1 mean x-vel diff %.3e" % d)

# 3. porous_drag = F: drag must be OFF on all ranks; parallel must match serial
inp = variant("nodrag", "F", "1e6")
o1 = run(1, inp); o4 = run(4, inp)
if o1 is None or o4 is None:
    check(False, "nodrag deck runs on 1 and 4 ranks")
else:
    sid = 2
    v1 = vel(o1, sid)[:, 0]; v4 = vel(o4, sid)[:, 0]
    t = o4.time(sid)
    d = abs(np.mean(v4) - np.mean(v1))
    check(d <= 1e-8*max(1.0, abs(np.mean(v1))), "nodrag np=4 vs np=1 mean x-vel diff %.3e" % d)
    check(np.mean(v4) > 2.0*1.5*(1 - math.exp(-2*t)),
          "nodrag np=4 velocity (%.4f) well above drag-limited value" % np.mean(v4))

print("nfail =", nfail)
sys.exit(1 if nfail else 0)
PYEOF

( cd "$SCRATCH/run" && python3 "$SCRATCH/check.py" "$SCRATCH/run" ) > "$SCRATCH/check.log" 2>&1
rc=$?
grep -E '^(ok|FAIL |run failed|nfail)' "$SCRATCH/check.log" | grep -v '^FAIL$' || true
if [[ $rc -ne 0 ]]; then
  tail -40 "$SCRATCH/check.log" | grep -v -x 'PASS\|FAIL'
  fail "behavioural checks failed"
fi
echo PASS
