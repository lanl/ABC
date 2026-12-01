#!/bin/bash
# Hidden verifier: Voller-Prakash porous drag option for the Truchas flow solver.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[[ -f $SRC/CMakeLists.txt ]] || fail "no Truchas tree at $SRC"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

# --- Mirror the tree and apply environment-compatibility shims ---------------
# The image's third-party stack is newer than this Truchas vintage (Petaca
# parameter_list API, HYPRE initialization) and lacks Chaco. These shims touch
# only environment glue, never the flow solver.
WS="$SCRATCH/src"
mkdir -p "$WS"
rsync -a --exclude .git "$SRC"/ "$WS"/ || fail "copy failed"

grep -rlE '\b(params|plist)%name\(\)' "$WS/src" 2>/dev/null | while read -r f; do
  sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g' "$f"
done
if [[ -f $WS/src/tools/RadE/patching/re_patch_type.F90 ]]; then
  sed -i 's/params%set_name(/params%set_path(/' "$WS/src/tools/RadE/patching/re_patch_type.F90"
fi
if [[ -f $WS/src/truchas/flow/algebraic_turb_model_type.F90 ]]; then
  sed -i -E "s/(this%cmu, *)0\.05_r8\)/\1default=0.05_r8)/; s/(this%ke_fraction, *)0\.1_r8\)/\1default=0.1_r8)/" \
    "$WS/src/truchas/flow/algebraic_turb_model_type.F90"
fi
python3 - "$WS/src/truchas/solver/hypre_ext.c" <<'EOF' || fail "hypre shim failed"
import sys, re
p = sys.argv[1]
s = open(p).read()
if 'HYPRE_Initialize' not in s:
    s = re.sub(r'(\bint\s+HYPRE_Ext_IJ(?:Matrix|Vector)Create\s*\([^)]*\)\s*\{\s*int ierr;)',
               r'\1\n  if (!HYPRE_Initialized()) HYPRE_Initialize();', s)
    open(p, 'w').write(s)
EOF

mkdir -p "$SCRATCH/chaco/lib"
printf 'int interface(void){return 1;}\n' > "$SCRATCH/chaco/stub.c"
gcc-11 -c -fPIC "$SCRATCH/chaco/stub.c" -o "$SCRATCH/chaco/stub.o" && \
  ar rcs "$SCRATCH/chaco/lib/libchaco.a" "$SCRATCH/chaco/stub.o" || fail "chaco stub failed"

# --- Configure and build the truchas executable ------------------------------
export CHACO_ROOT="$SCRATCH/chaco"
export TRUCHAS_SOURCE_DIR="$WS"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A6 -E 'Error|FAILED' "$SCRATCH/build.log" | head -60 >&2; fail "build failed"; }
EXE="$(ls "$SCRATCH"/build/src/truchas/t-* 2>/dev/null | head -1)"
[[ -x $EXE ]] || fail "truchas executable not found"

# --- Run the behavioural checks ----------------------------------------------
python3 - "$EXE" "$SCRATCH/runs" <<'PYEOF'
import sys, os, subprocess, h5py, numpy as np

exe, root = sys.argv[1], sys.argv[2]
os.makedirs(root, exist_ok=True)
nfail = 0

def deck(flow, zsolid=0.5, nz=1, mu=1e-3):
    return f"""&MESH
  x_axis%coarse_grid = 0.0, 20.0
  x_axis%intervals   = 20
  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals   = 5
  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals   = {nz}
/
&OUTPUTS
  output_t = 0.0, 1.0, 2.0
  output_dt = 1.0, 1.0
/
&PHYSICS
  flow = T
  materials = 'solid', 'liquid'
/
&NUMERICS
  dt_constant = 0.015625
/
&FLOW
  courant_number = 0.25
  viscous_implicitness = 0.5
{flow}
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
  translation_pt = 0.0, 0.0, {zsolid}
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
  viscosity = {mu}
/
&MATERIAL
  name = 'solid'
  density = 1
/
"""

def run(name, text):
    d = os.path.join(root, name)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name + ".inp"), "w") as f:
        f.write(text)
    try:
        r = subprocess.run(["mpiexec", "-n", "1", exe, "-o:out", "-f", name + ".inp"],
                           cwd=d, capture_output=True, text=True, timeout=600)
        rc = r.returncode
        log = r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        rc, log = -999, "timeout"
    return rc, d, log

def series(d, name):
    f = h5py.File(os.path.join(d, "out", name + ".h5"), "r")
    s = f["Simulations/MAIN/Series Data"]
    out = []
    for k in s.keys():
        g = s[k]
        out.append((float(g.attrs["time"]), g["Z_VC"][:], g["VOF"][:]))
    out.sort(key=lambda x: x[0])
    return out

def theta_recurrence(theta, a, g, dt=1.0/64, times=(1.0, 2.0)):
    u, t, res = 0.0, 0.0, {}
    nsteps = int(round(max(times) / dt))
    for n in range(1, nsteps + 1):
        u = (u * (1 - (1 - theta) * a * dt) + dt * g) / (1 + theta * a * dt)
        t = n * dt
        for tt in times:
            if abs(t - tt) < 1e-12:
                res[tt] = u
    return res

def check(label, ok, msg=""):
    global nfail
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else ": " + msg))
    if not ok:
        nfail += 1

rho, gradp = 1e3, 3000.0  # 60000 Pa over 20 m
g = gradp / rho           # 3 m/s^2

def uniform_case(name, flow, lam, mu, D0, theta, tol=1e-5):
    zsolid = lam  # liquid occupies z < plane height
    rc, d, log = run(name, deck(flow, zsolid=zsolid, mu=mu))
    if rc != 0:
        check(name + " runs", False, "truchas exited %d\n%s" % (rc, log[-1500:]))
        return
    a = mu * D0 * (1 - lam) ** 2 / lam ** 3 / rho
    ref = theta_recurrence(theta, a, g)
    ser = series(d, name)
    for t, u, vof in ser:
        if t in ref:
            ux = u[:, 0]
            err = np.max(np.abs(ux - ref[t]))
            check("%s x-velocity t=%g" % (name, t), err <= tol * max(1.0, abs(ref[t])),
                  "expected %.8g, got range [%.8g, %.8g]" % (ref[t], ux.min(), ux.max()))
            tr = np.max(np.abs(u[:, 1:]))
            check("%s transverse velocity t=%g" % (name, t), tr <= 1e-9, "max |v|,|w| = %g" % tr)
    if not any(t in ref for t, _, _ in ser):
        check(name + " output times", False, "no output at t=1,2")

# 1. lambda=0.5, D0=1e6, mu=1e-3, theta=0.5 (trapezoid)
uniform_case("trap", "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 0.5",
             0.5, 1e-3, 1e6, 0.5)
# 2. Same, drag_implicitness omitted -> default theta = 1 (fully implicit)
uniform_case("default_theta", "  porous_drag = T\n  drag_coef = 1e6", 0.5, 1e-3, 1e6, 1.0)
# 3. Explicit theta = 0
uniform_case("explicit", "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 0.0",
             0.5, 1e-3, 1e6, 0.0)
# 4. lambda=0.8, theta=0.5 : weak drag
uniform_case("weak", "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 0.5",
             0.8, 1e-3, 1e6, 0.5)
# 5. lambda=0.2, mu=2e-3, theta=1 : strong drag (Darcy steady state)
uniform_case("strong", "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 1.0",
             0.2, 2e-3, 1e6, 1.0)
# 6. lambda=0.5, D0=4e5, theta=0.5 : different coefficient
uniform_case("coef", "  porous_drag = T\n  drag_coef = 4e5\n  drag_implicitness = 0.5",
             0.5, 1e-3, 4e5, 0.5)

# 7. No drag when porous_drag is absent (default false)
rc, d, log = run("nodrag", deck("  inviscid = F"))
if rc != 0:
    check("nodrag runs", False, log[-1500:])
else:
    for t, u, vof in series(d, "nodrag"):
        if abs(t - 2.0) < 1e-12:
            err = np.max(np.abs(u[:, 0] - 6.0))
            check("nodrag x-velocity t=2", err <= 1e-4, "max err %g" % err)

# 8. Mixed column: solid (lambda=0), mushy (lambda=0.5), and pure liquid (lambda=1) layers
rc, d, log = run("mixed", deck("  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 0.5",
                               zsolid=0.375, nz=4))
if rc != 0:
    check("mixed runs", False, log[-1500:])
else:
    ref = theta_recurrence(0.5, 1e-3 * 1e6 * 0.25 / 0.125 / rho, g)
    for t, u, vof in series(d, "mixed"):
        if abs(t - 2.0) > 1e-12:
            continue
        fl = vof[:, 1]
        if not np.all(np.isfinite(u)):
            check("mixed finite velocity", False, "non-finite velocity")
            continue
        m0, mh, m1 = fl < 1e-6, np.abs(fl - 0.5) < 1e-6, fl > 1 - 1e-6
        check("mixed layer structure", m0.any() and mh.any() and m1.any(), "unexpected vof layout")
        if m0.any():
            check("mixed solid cells at rest", np.max(np.abs(u[m0])) <= 1e-8,
                  "max %g" % np.max(np.abs(u[m0])))
        if mh.any():
            err = np.max(np.abs(u[mh, 0] - ref[2.0]))
            check("mixed mushy cells", err <= 1e-3, "expected ~%.6g, got [%.6g,%.6g]"
                  % (ref[2.0], u[mh, 0].min(), u[mh, 0].max()))
        if m1.any():
            err = np.max(np.abs(u[m1, 0] - 6.0))
            check("mixed pure-liquid cells undragged", err <= 1e-3,
                  "expected ~6, got [%.6g,%.6g]" % (u[m1, 0].min(), u[m1, 0].max()))

# 9. Input validation: these must terminate with an error (non-zero exit)
bad = {
    "bad_missing_coef": "  porous_drag = T",
    "bad_zero_coef": "  porous_drag = T\n  drag_coef = 0.0",
    "bad_neg_coef": "  porous_drag = T\n  drag_coef = -1e6",
    "bad_theta_hi": "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = 1.5",
    "bad_theta_lo": "  porous_drag = T\n  drag_coef = 1e6\n  drag_implicitness = -0.25",
}
for name, flow in bad.items():
    rc, d, log = run(name, deck(flow))
    check(name + " rejected", rc != 0 and rc != -999, "truchas exited %d" % rc)

print("verify: %d failure(s)" % nfail)
sys.exit(1 if nfail else 0)
PYEOF
rc=$?
[[ $rc -eq 0 ]] || fail "behavioural checks failed"

echo PASS
exit 0
