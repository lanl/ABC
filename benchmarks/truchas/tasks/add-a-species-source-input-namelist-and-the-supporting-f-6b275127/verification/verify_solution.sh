#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
fail() { echo "verify: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { grep -i -B2 -A8 error "$SCRATCH/build.log" | head -80; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do [[ -f $c && -x $c ]] && EXE="$c"; done
[[ -n $EXE ]] || fail "truchas executable not found"
export PYTHONPATH="$TRUCHAS_BUILD_DIR/src/python${PYTHONPATH:+:$PYTHONPATH}"

RUN="$SCRATCH/run"; mkdir -p "$RUN"
base64 -d > "$RUN/mesh.gen.gz" <<'B64EOF'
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
k4R87Cb5ow/8mszthGeSod9R4xvaB7mB9ng3eSv4GL9N8Ku89LfU8h6mg/wCPm8CLuZh9O1Culk+
tb0P/QiU6yjU/6gav02Ir/LSF983S4d+7T/tnXtwVdUVxnMlCaCptbwjRBQoRUFBHimIMYQQHoIC
Y7V1xpk+xvGPTqdD7ZTaYrW1dkofozTmcXPvzQOUVkdrq1Yp6KiI+ChVq6gV0dEWpSo6VrFUwWrX
nvs7ePIlZ/ZNlEk77Dvzzcq5Z629z/72Ofvsldnfvny/kXo2Hvye8Z7n6CO/jJzX43TC+Yycz/Oz
5Z7I5p//G+7pwE6X82k5H32fkeOsHLfJcavHPy3HOU99Wt41ctzuKc9Xv9bX5PFv5Hht3lbDV/W1
cpwT25rgd534ZcSm5Tjr8W9OiOf6u9ipCd/3tdX7M5twf2r/Nnvun5ynv339X5/gv076NeJ/nfRX
VvqpVb5Py/lD3E9dnoOePh++56un/DYl1N+awG9bwnMR+bfL+UKfi0+a3+YEfpUHHz8tnv7JdC7n
YHtb5LhReNBx5lC1v9nTnlxnng72Z1r6saf1X5PAb4vnftPxtb2X9Sf1b1L/ab16X/e0/qYC76+I
f32e2uS4p/W3JNz/Oh5H43ubPO+tH7P/GwrkP3pftEu9HcJDb/lvLpD/poT7P9PL+jMFtn+tvM/W
JvTDxx0fMgnvvaaE8jOe9vvON3vG/bTn/k574vV+TYpPur4mT/0Zz/2XTbg+LU/PZzz+eqzzEu2v
Vk+8xun1ZD3l5zzXn/bEZz3XK/ODLs+tWh1XGmSc0/PphPPR+Fgv5TdKfL3E67ie8Xyf9lz3Gqk3
K/FqdV7TmFB/2jP/CfbQWO2XpPMN3b8Xusw7Wgoc/5s8eXubZzwsMC9IfF9o3NXd5y2J9Td0/57W
cTDxvNb/q4Trbymw/Znux63E8/r/ioR5hu992qW/ZBz2tr85Yd7R6qk/m3C9Sdfnq785obxcge1v
9bQ/6+n/NQn+Sfdvi6d92e6fjy71Z3rZ/777P1fg/RfVn+th/b7yfee7X7m8jCXBkS105fK2P+X9
55T03crlSb1auTz5he2/7G7lctSSslfcWsD/1ZXLuqNH+6jOcTdWdD7ecFzn41vu7Xy8YsGsVZ13
wS0tKvpq7fqdqeJIhVzmftg72k9V48MnfMInfMInfMLn//PjJj5uDxm3PcqRKCFG2N8np9gDxmyJ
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
bLDBBhtssMEGG+zhbv8LlrKH0ysEAQA=
B64EOF
gunzip "$RUN/mesh.gen.gz" || fail "mesh decode failed"

# ---------------------------------------------------------------- deck A
cat > "$RUN/a.inp" <<'EOF'
Hidden check A: block-wise constant and function sources, default comp_id

&MESH
  mesh_file = 'mesh.gen'
/
&OUTPUTS
  output_t = 0.0, 1.0
  output_dt = 1.0
/
&NUMERICS
  dt_init = 1.0d-3
  dt_min  = 1.0d-6
  dt_max  = 0.05
  dt_grow = 5.0
/
&PHYSICS
  materials = 'stuff'
  species_transport = T
  number_of_species = 3
/
&DIFFUSION_SOLVER
  abs_conc_tol = 0.0
  rel_conc_tol = 1.0e-5
  nlk_tol = 0.01
/
&SPECIES_SOURCE
  cell_set_ids = 1
  source = 2.0
/
&SPECIES_SOURCE
  comp_id = 1
  cell_set_ids = 2
  source_func = 'f1'
/
&FUNCTION
  name = 'f1'
  type = 'polynomial'
  poly_coefficients = 3.0
  poly_exponents(:,1) = 2, 0, 0, 0
/
&SPECIES_SOURCE
  comp_id = 2
  cell_set_ids = 1, 2
  source_func = 'f2'
/
&FUNCTION
  name = 'f2'
  type = 'polynomial'
  poly_coefficients = 1.0, 1.0
  poly_exponents(:,1) = 0, 0, 0, 0
  poly_exponents(:,2) = 0, 1, 0, 0
/
&SPECIES_BC
  name = 'c1'
  comp_id = 1
  face_set_ids = 1, 2, 3
  type = 'flux'
  flux = 0.0
/
&SPECIES_BC
  name = 'c2'
  comp_id = 2
  face_set_ids = 1, 2, 3
  type = 'flux'
  flux = 0.0
/
&SPECIES_BC
  name = 'c3'
  comp_id = 3
  face_set_ids = 1, 2, 3
  type = 'flux'
  flux = 0.0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1, 2
  material_name = 'stuff'
  temperature = 0.0
  conc(1) = 1.0
  conc(2) = 2.0
  conc(3) = 5.0
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  diffusivity(1) = 1.0e-8
  diffusivity(2) = 1.0e-8
  diffusivity(3) = 1.0e-8
/
EOF

# ---------------------------------------------------------------- deck B
cat > "$RUN/b.inp" <<'EOF'
Hidden check B: diffusion with space/time dependent sources

&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 21
  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals   = 21
  z_axis%coarse_grid = 0.0, 0.1
  z_axis%intervals   = 3
/
&OUTPUTS
  output_t = 0.0, 1.0
  output_dt = 1.0
/
&NUMERICS
  dt_init = 1.0d-3
  dt_min  = 1.0d-5
  dt_grow = 10.0
/
&PHYSICS
  materials = 'stuff'
  species_transport = T
  number_of_species = 2
/
&DIFFUSION_SOLVER
  abs_conc_tol = 0.0
  rel_conc_tol = 1.0e-4
  nlk_tol = 0.01
/
&SPECIES_SOURCE
  comp_id = 2
  cell_set_ids = 1
  source_func = 'conc2-src'
/
&FUNCTION
  name = 'conc1-src'
  type = 'polynomial'
  poly_coefficients = 8.0, 4.0, -4.0
  poly_exponents(:,1) = 1, 0, 0, 0
  poly_exponents(:,2) = 0, 1, 0, 0
  poly_exponents(:,3) = 0, 2, 0, 0
/
&SPECIES_SOURCE
  comp_id = 1
  cell_set_ids = 1
  source_func = 'conc1-src'
/
&FUNCTION
  name = 'conc2-src'
  type = 'polynomial'
  poly_coefficients = 3.0, 3.0
  poly_exponents(:,1) = 2, 1, 0, 0
  poly_exponents(:,2) = 2, 0, 1, 0
/
&SPECIES_BC
  name = 'left/right for c1'
  comp_id = 1
  face_set_ids = 1, 2
  type = 'concentration'
  conc = 1.0
/
&SPECIES_BC
  name = 'symmetry for c1'
  comp_id = 1
  face_set_ids = 3, 4, 5, 6
  type = 'flux'
  flux = 0.0
/
&SPECIES_BC
  name = 'c2'
  comp_id = 2
  face_set_ids = 1, 2, 3, 4
  type = 'concentration'
  conc_func = 'c2-bv'
/
&SPECIES_BC
  name = 'symmetry for c2'
  comp_id = 2
  face_set_ids = 5, 6
  type = 'flux'
  flux = 0.0
/
&FUNCTION
  name = 'c2-bv'
  type = 'polynomial'
  poly_coefficients = 2.0, 1.0, 1.0
  poly_exponents(:,1) = 0, 0, 0, 0
  poly_exponents(:,2) = 3, 1, 0, 0
  poly_exponents(:,3) = 3, 0, 1, 0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 0.0
  conc(1) = 1.0
  conc(2) = 2.0
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  diffusivity(1) = 1.0
  diffusivity(2) = 1.0
/
EOF

runt() { # name nprocs
  ( cd "$RUN" && timeout 300 mpiexec -n "$2" "$EXE" -o:"$1_output" -f "$1.inp" > "$1.log" 2>&1 )
}

runt a 4 || { tail -30 "$RUN/a.log"; fail "deck A run failed"; }
runt b 4 || { tail -30 "$RUN/b.log"; fail "deck B run failed"; }

python3 - "$RUN" <<'PYEOF' || fail "source-term results incorrect"
import sys, os
import numpy as np
import truchas
run = sys.argv[1]
nfail = 0
def chk(name, got, exact, tol):
    global nfail
    err = np.max(np.abs(got - exact) / np.abs(exact))
    ok = err <= tol
    print("%s: %s max rel err = %.3e (tol %.1e)" % ("PASS" if ok else "FAIL", name, err, tol))
    if not ok: nfail += 1

sid = 2
d = truchas.TruchasData(os.path.join(run, "a_output", "a.h5"))
t = d.time(sid)
assert abs(t - 1.0) < 1e-12, t
xc = d.centroids(); b = d.blockid()
chk("A phi1", d.field(sid, "phi1"), np.where(b == 1, 1 + 2*t, 1 + t**3), 2e-3)
chk("A phi2", d.field(sid, "phi2"), 2 + t*(1 + xc[:,0]), 1e-4)
chk("A phi3", d.field(sid, "phi3"), 5.0 + 0*xc[:,0], 1e-8)

d = truchas.TruchasData(os.path.join(run, "b_output", "b.h5"))
t = d.time(sid)
assert abs(t - 1.0) < 1e-12, t
xc = d.centroids()
chk("B phi1", d.field(sid, "phi1"), 1 + 4*t*xc[:,0]*(1 - xc[:,0]), 1e-2)
chk("B phi2", d.field(sid, "phi2"), 2 + (t**3)*(xc[:,0] + xc[:,1]), 1e-4)
sys.exit(1 if nfail else 0)
PYEOF

# ---------------------------------------------------------------- invalid input
mkbad() { # name, replacement namelist text
  python3 - "$RUN/a.inp" "$RUN/$1.inp" "$2" <<'PYEOF'
import sys
src, dst, repl = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src).read()
old = "&SPECIES_SOURCE\n  cell_set_ids = 1\n  source = 2.0\n/\n"
assert old in text
text = text.replace(old, repl + "\n", 1)
open(dst, "w").write(text)
PYEOF
}
mkbad bad_comp_hi $'&SPECIES_SOURCE\n  comp_id = 4\n  cell_set_ids = 1\n  source = 2.0\n/' || fail "internal deck error"
mkbad bad_comp_lo $'&SPECIES_SOURCE\n  comp_id = 0\n  cell_set_ids = 1\n  source = 2.0\n/' || fail "internal deck error"
mkbad bad_both    $'&SPECIES_SOURCE\n  comp_id = 3\n  cell_set_ids = 1\n  source = 2.0\n  source_func = "f1"\n/' || fail "internal deck error"
mkbad bad_neither $'&SPECIES_SOURCE\n  comp_id = 3\n  cell_set_ids = 1\n/' || fail "internal deck error"
mkbad bad_nocells $'&SPECIES_SOURCE\n  comp_id = 3\n  source = 2.0\n/' || fail "internal deck error"
for n in bad_comp_hi bad_comp_lo bad_both bad_neither bad_nocells; do
  if runt "$n" 1; then
    tail -15 "$RUN/$n.log"
    fail "invalid SPECIES_SOURCE input ($n) was accepted (run exited 0)"
  fi
  if grep -q "truchas terminated normally" "$RUN/$n.log"; then fail "invalid input ($n) ran to completion"; fi
  echo "PASS: invalid input $n rejected"
done

# ---------------------------------------------------------------- existing species decks using COMP_ID
LIST="$(/opt/truchas-tools/test-truchas.sh -N -R '^(ds3|ds5|ds6|diffusion-mtc)$' 2>&1)" || true
echo "$LIST" | grep -q "Total Tests: 4" || { echo "$LIST"; fail "expected regression tests ds3, ds5, ds6, diffusion-mtc not registered"; }
/opt/truchas-tools/test-truchas.sh -R '^(ds3|ds5|ds6|diffusion-mtc)$' > "$SCRATCH/ctest.log" 2>&1 || { tail -60 "$SCRATCH/ctest.log"; fail "existing species regression tests failed"; }
grep -q "100% tests passed, 0 tests failed out of 4" "$SCRATCH/ctest.log" || { tail -30 "$SCRATCH/ctest.log"; fail "existing species regression tests did not all pass"; }

echo PASS
exit 0
