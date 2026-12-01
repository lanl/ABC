#!/bin/bash
# Hidden verifier: over-constrained (>=3 displacement BC) solid-mechanics nodes
# must select three genuinely linearly independent normal directions.
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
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
  [[ -f $c && -x $c ]] && EXE="$c"
done
[[ -n $EXE ]] || fail "truchas executable not found"

CASES="$SCRATCH/cases"
mkdir -p "$CASES"

# Generate input decks.
#  rotZ<ang>: unit cube (3x3x3 hexes) rotated about z by <ang> degrees.
#    Face set 1 (original x-min face) carries displacement-n, displacement-x
#    and displacement-z; face set 3 (original y-min face) carries
#    displacement-n.  Along the shared edge each node has 4 displacement BCs
#    whose normals (two rotated in-plane face normals, x, z) contain coplanar,
#    pairwise-oblique triples.  Data correspond to a rigid translation (0,0,DZ).
#  ortho: unrotated cube, face set 1 with displacement-n, -y, -z and face set 3
#    with displacement-n, consistent with rigid translation (0.01,-0.02,0.03).
#    Edge nodes carry an anti-parallel pair (-y face normal and +y).
python3 - "$CASES" <<'PYEOF'
import sys, os
outdir = sys.argv[1]

head = """&MESH
  x_axis%coarse_grid = 0.0, 1.0
  y_axis%coarse_grid = 0.0, 1.0
  z_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 3
  y_axis%intervals   = 3
  z_axis%intervals   = 3
  rotation_angles = 0.0, 0.0, {ang}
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
  nlk_max_vectors = 10
  maximum_iterations = 500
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
"""
def bc(name, fs, typ, val):
    return f"&SOLID_MECHANICS_BC\n  name = '{name}'\n  face_set_ids = {fs}\n  type = '{typ}'\n  displacement = {val!r}\n/\n"

cases = {}
for ang, dz in [(30.0, -0.02), (45.0, 0.03), (60.0, 0.05)]:
    deck = head.format(ang=ang)
    deck += bc('n-xmin', 1, 'displacement-n', 0.0)
    deck += bc('n-ymin', 3, 'displacement-n', 0.0)
    deck += bc('x-xmin', 1, 'displacement-x', 0.0)
    deck += bc('z-xmin', 1, 'displacement-z', dz)
    cases[f"rotz{int(ang)}"] = (deck, (0.0, 0.0, dz))

u = (0.01, -0.02, 0.03)
deck = head.format(ang=0.0)
deck += bc('n-xmin', 1, 'displacement-n', -u[0])
deck += bc('n-ymin', 3, 'displacement-n', -u[1])
deck += bc('y-xmin', 1, 'displacement-y', u[1])
deck += bc('z-xmin', 1, 'displacement-z', u[2])
cases["ortho"] = (deck, u)

with open(os.path.join(outdir, "expected.txt"), "w") as f:
    for name, (deck, uu) in cases.items():
        with open(os.path.join(outdir, name + ".inp"), "w") as g:
            g.write(deck)
        f.write(f"{name} {uu[0]!r} {uu[1]!r} {uu[2]!r}\n")
PYEOF

status=0
while read -r name ux uy uz <&3; do
  echo "== case $name (expect uniform displacement $ux $uy $uz)"
  ( cd "$CASES" && timeout 300 mpiexec -n 1 "$EXE" -f -o:"$CASES/out-$name" "$name.inp" < /dev/null ) \
      > "$CASES/$name.stdout" 2>&1 || {
    grep -E "PANIC|FATAL|Assertion|NLK" "$CASES/$name.stdout" | head -5 || true
    echo "case $name: truchas run failed"
    status=1
    continue
  }
  python3 - "$CASES/out-$name/$name.h5" "$ux" "$uy" "$uz" <<'PYEOF' || status=1
import sys, h5py, numpy as np
path = sys.argv[1]
u = np.array([float(v) for v in sys.argv[2:5]])
with h5py.File(path, "r") as f:
    series = f["Simulations/MAIN/Series Data"]
    names = sorted(series.keys(), key=lambda s: int(s.split()[-1]))
    d = series[names[-1]]["Displacement"][:]
err = np.abs(d - u[None, :]).max()
print(f"  max |displacement - expected| = {err:.3e}")
if not np.isfinite(err) or err > 1e-7:
    print("  displacement does not match rigid translation")
    sys.exit(1)
PYEOF
done 3< "$CASES/expected.txt"
[[ $status -eq 0 ]] || fail "one or more over-constrained-node cases failed"

echo "== regression tests"
TEST_JOBS=4 /opt/truchas-tools/test-truchas.sh -R '^(stretch-x|stretch-y|stretch-z|stretch-rotated|stretch-tet|stretch-wed|contact-0)$' \
    > "$SCRATCH/ctest.log" 2>&1 || { tail -60 "$SCRATCH/ctest.log"; fail "solid-mechanics regression tests failed"; }
grep -q "100% tests passed, 0 tests failed out of 7" "$SCRATCH/ctest.log" \
  || { tail -30 "$SCRATCH/ctest.log"; fail "expected 7 regression tests to pass"; }

echo PASS
