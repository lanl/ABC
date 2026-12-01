#!/bin/bash
# Hidden verifier: contact contributions to the BoomerAMG (full-matrix) SM preconditioner.
set -euo pipefail
fail() { echo "VERIFY: $*"; echo FAIL; exit 1; }
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[ -f "$SRC/CMakeLists.txt" ] || fail "no Truchas tree at $SRC"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

echo "== integrity of test drivers / reference data"
cd "$SRC"
sha256sum -c --quiet - <<'SUMS' || fail "protected test drivers, meshes or golden data were modified"
ac224d189ed2b8db3b1fb99d7bcfd4f2dab0097f1655ffa919b25d737a1a463e  test/sm-contact/test0.py
b278ada1a25f26ac53ea790f658a27583a764f817add1fbb01cd3400fa9b9e12  test/sm-contact/test1.py
95adfe1e36083b31fa37b36ee074f22f87afe629281002c17a8ac43cc4cb67e9  test/sm-contact/rot-gap-xyz.gen
b480618e77b0e5178702ff4cda9f4264d283546cce3457844a677868c8e33c11  test/sm-contact/contact-0_golden/contact-0.h5
5c34791d34f402647ea1534d52d841f4d7319025bb2ebf72e130a69236ec4431  test/sm-contact/contact-1_golden/contact-1.h5
0c87ebc461b1afcb60d04d838525cc705a9958772c161a1bf9010913d48b9f5d  test/contact-box-open/test.py
6ac5b0046c0f916a5698e72fd9339941d18dd597d6e87ed2f0610d0d3213cf27  test/contact-box-open/rotated-cube.exo
8deb8dbd438b4283639ad0e91df96ddb3b2624d51ca4f5ce011de80bbdd60184  test/contact-box-open/contact-box-open_golden/contact-box-open.h5
024ba690db31bb248d812941ad202a5c33d94b6e9a4f3e3334ccdfd1729610a2  test/contact-box-close/test.py
6ac5b0046c0f916a5698e72fd9339941d18dd597d6e87ed2f0610d0d3213cf27  test/contact-box-close/rotated-cube.exo
e75250724cb06a4fa133d0e5cdb62c4dfca91cfa1198ccbb4324c9b145237d03  test/contact-box-close/contact-box-close_golden/contact-box-close.h5
12418c70f4d112d53758668a3b5317f728369644d71fff51f7aa7378be7b60ea  test/sm-stretch/test-stretch-contact.py
baf343574080600ea68773b67373f0113431037b3074c5850cd29918066001d3  test/sm-stretch/gap-x.gen
SUMS

echo "== copying tree to scratch"
mkdir -p "$SCRATCH/src"
rsync -a --exclude='.git' --exclude='/build' --exclude='/install' "$SRC/" "$SCRATCH/src/"

echo "== installing canonical contact input decks (explicit BoomerAMG preconditioner)"
cat > "$SCRATCH/src/test/sm-contact/contact-0.inp" <<'DECK_EOF_0'
&MESH
  mesh_file = 'rot-gap-xyz.gen'
  coordinate_scale_factor = 1e-3
  interface_side_sets = 11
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
  preconditioner_method = "boomeramg"
  abs_stress_tol = 1e-11
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 2e10
  tm_lame2 = 1e10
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

x&SOLID_MECHANICS_BC
  name = 'displn'
  face_set_ids = 2
  type = 'displacement-n'
  displacement = -1e-6
/

&SOLID_MECHANICS_BC
  name = 'tracn'
  face_set_ids = 2
  type = 'traction-n'
  traction = -1e5
/

&SOLID_MECHANICS_BC
  name = 'contact'
  !face_set_ids = 10, 11 !, 12
  face_set_ids = 11
  type = 'gap-contact'
/
DECK_EOF_0
cat > "$SCRATCH/src/test/sm-contact/contact-1.inp" <<'DECK_EOF_1'
&MESH
  mesh_file = 'rot-gap-xyz.gen'
  coordinate_scale_factor = 1e-3
  interface_side_sets = 10, 11 !, 12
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
  preconditioner_method = "boomeramg"
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
  nlk_max_vectors = 5
  maximum_iterations = 500
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 2e10
  tm_lame2 = 1e10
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

x&SOLID_MECHANICS_BC
  name = 'displn'
  face_set_ids = 2
  type = 'displacement-n'
  displacement = -1e-6
/

&SOLID_MECHANICS_BC
  name = 'tracn'
  face_set_ids = 2
  type = 'traction-n'
  traction = -1e5
/

&SOLID_MECHANICS_BC
  name = 'contact'
  face_set_ids = 10, 11 !, 12
  type = 'gap-contact'
/
DECK_EOF_1
cat > "$SCRATCH/src/test/contact-box-open/contact-box-open.inp" <<'DECK_EOF_2'
&OUTPUTS
  output_t = 0.0, 50.0, 53.0, 150.0
  output_dt = 100.0, 100.0, 100.0
  output_dt_multiplier = 1
  !short_output_dt_multiplier = 1
  !long_output_dt_multiplier = 5
  !Long_Edit_Bounding_Coords = 0.0, 8.0e-2, 0.00, 8.0e-2, 0.00, 8.0e-2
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
  preconditioner_method = "boomeramg"
  abs_stress_tol = 1e-15
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
  nlk_max_vectors = 10
  maximum_iterations = 500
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
  name = 'left/right/front/bottom/top ends -- no normal displacement'
  face_set_ids = 1, 2, 3, 5, 6
  type = 'displacement-n'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'gap interface'
  face_set_ids = 10
  type = 'gap-contact'
/

define the material properties (aluminum, SI units)
Elastic constants (stresses) in MPa to make test checking easier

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
DECK_EOF_2
cat > "$SCRATCH/src/test/contact-box-close/contact-box-close.inp" <<'DECK_EOF_3'
&OUTPUTS
  output_t = 0.0, 50.0, 53.0, 150.0
  output_dt = 100.0, 100.0, 100.0
  output_dt_multiplier = 1
  !short_output_dt_multiplier = 1
  !long_output_dt_multiplier = 5
  !Long_Edit_Bounding_Coords = 0.0, 8.0e-2, 0.00, 8.0e-2, 0.00, 8.0e-2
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
  verbose_stepping = .true.
/

&SOLID_MECHANICS
  preconditioner_method = "boomeramg"
  abs_stress_tol = 1e-15
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
  nlk_max_vectors = 15
  maximum_iterations = 500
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
  temperature = 288.0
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
  smooth_step_y0 = 288.0
  smooth_step_x1 = 100.0
  smooth_step_y1 = 308.0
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
  name = 'left/right/front/bottom/top ends -- no normal displacement'
  face_set_ids = 1, 2, 3, 5, 6
  type = 'displacement-n'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'gap interface'
  face_set_ids = 10
  type = 'gap-contact'
/

define the material properties (aluminum, SI units)
Elastic constants (stresses) in MPa to make test checking easier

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
DECK_EOF_3
cat > "$SCRATCH/src/test/sm-stretch/stretch-contact.inp" <<'DECK_EOF_4'
Stretch problem. Applies a linear displacement BC on opposite faces. This forms
a set of problems, alternating direction and using either normal or hardwired
BCs. The variants applying the BCs in specified directions should produce
exactly the same result as the version applying the displacement in the normal
direction.

&MESH
  mesh_file = 'gap-x.gen'
  interface_side_sets = 10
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
  preconditioner_method = "boomeramg"
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 1.0
  tm_lame2 = 1.0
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
  name = 'displx0'
  face_set_ids = 1
  type = 'displacement-x'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'disply0'
  face_set_ids = 1
  type = 'displacement-y'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'displz0'
  face_set_ids = 1
  type = 'displacement-z'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'displx1'
  face_set_ids = 2
  type = 'displacement-x'
  displacement = 1
/

&SOLID_MECHANICS_BC
  name = 'disply1'
  face_set_ids = 2
  type = 'displacement-y'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'displz1'
  face_set_ids = 2
  type = 'displacement-z'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'contact'
  face_set_ids = 10
  type = 'gap-contact'
/
DECK_EOF_4
cat > "$SCRATCH/src/test/sm-stretch/compress-contact.inp" <<'DECK_EOF_5'
Stretch problem. Applies a linear displacement BC on opposite faces. This forms
a set of problems, alternating direction and using either normal or hardwired
BCs. The variants applying the BCs in specified directions should produce
exactly the same result as the version applying the displacement in the normal
direction.

&MESH
  mesh_file = 'gap-x.gen'
  interface_side_sets = 10
  !rotation_angles = 45, 45, 45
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
  preconditioner_method = "boomeramg"
  maximum_iterations = 500
  nlk_max_vectors = 5
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 2e10
  tm_lame2 = 1e10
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
  name = 'displ-l'
  face_set_ids = 1, 3
  type = 'displacement-n'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'displ-r'
  face_set_ids = 2
  type = 'displacement-n'
  displacement = -1e-4
/

&SOLID_MECHANICS_BC
  name = 'contact'
  face_set_ids = 10
  type = 'gap-contact'
/
DECK_EOF_5
cat > "$SCRATCH/src/test/sm-stretch/compress-x.inp" <<'DECK_EOF_6'
Stretch problem. Applies a linear displacement BC on opposite faces. This forms
a set of problems, alternating direction and using either normal or hardwired
BCs. The variants applying the BCs in specified directions should produce
exactly the same result as the version applying the displacement in the normal
direction.

&MESH
  x_axis%coarse_grid = -0.5, 0.5
  y_axis%coarse_grid = -0.5, 0.5
  z_axis%coarse_grid = -0.5, 0.5
  x_axis%intervals   = 20
  y_axis%intervals   = 4
  z_axis%intervals   = 4
  !rotation_angles = 45, 45, 45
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
  preconditioner_method = "boomeramg"
  maximum_iterations = 2000
  abs_displ_tol = 1e100
  rel_displ_tol = 1e100
  abs_stress_tol = 1e-10
/

&MATERIAL
  name = 'stuff'
  density = 1.0
  tm_lame1 = 2e10
  tm_lame2 = 1e10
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
  name = 'displ-l'
  face_set_ids = 1, 3
  type = 'displacement-n'
  displacement = 0
/

&SOLID_MECHANICS_BC
  name = 'displ-r'
  face_set_ids = 2
  type = 'displacement-n'
  displacement = -1e-4
/
DECK_EOF_6

export TRUCHAS_SOURCE_DIR="$SCRATCH/src"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { grep -iE -B2 -A5 'error' "$SCRATCH/build.log" | head -80; fail "build failed"; }

CONTACT="contact-0 contact-1 contact-box-open contact-box-close stretch-contact"
GUARD="stretch-x stretch-y stretch-z stretch-rotated stretch-tet stretch-wed shear sm-restart viscoplastic-1d"
ALL="$CONTACT $GUARD"
REGEX="^($(echo $ALL | tr ' ' '|'))\$"

/opt/truchas-tools/test-truchas.sh -N -R "$REGEX" > "$SCRATCH/list.log" 2>&1 || true
for t in $ALL; do
  grep -qE "Test +#[0-9]+: $t\$" "$SCRATCH/list.log" || fail "required test '$t' is not registered"
done

echo "== running tests"
set +e
/opt/truchas-tools/test-truchas.sh -R "$REGEX" > "$SCRATCH/test.log" 2>&1
set -e
grep -E 'Test +#' "$SCRATCH/test.log" || true

bad=0
for t in $ALL; do
  if ! grep -qE "Test +#[0-9]+: $t \.+ +Passed" "$SCRATCH/test.log"; then
    echo "VERIFY: test $t did not pass"; bad=1
  fi
done
if [ $bad -ne 0 ]; then
  grep -E 'NLK BCE solve FAILED|FATAL|FAIL:' "$SCRATCH/test.log" | sort | uniq | head -40 || true
  fail "one or more required tests failed"
fi

echo "all required tests passed"
echo PASS
