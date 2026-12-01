#!/bin/bash
# Hidden verifier: default 'slip' flow BC on boundary faces with no user FLOW_BC.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export OMPI_MCA_rmaps_base_oversubscribe=1
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export CCACHE_DISABLE=1
PY=/usr/bin/python3
[ -x "$PY" ] || PY=python3

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source root inside the workspace
if [ -f "$SRC/CMakeLists.txt" ] && [ -d "$SRC/src/truchas" ]; then TSRC="$SRC"
elif [ -f "$SRC/truchas/CMakeLists.txt" ] && [ -d "$SRC/truchas/src/truchas" ]; then TSRC="$SRC/truchas"
else fail "cannot find Truchas source tree under $SRC"; fi

# ---- compatibility layer: lets this 2018 Truchas tree build/run against the image's newer TPLs ----
compat_setup_tools() {
  # $1 = scratch dir for fake tool shims
  local F="$1"
  mkdir -p "$F/bin" "$F/inc" "$F/lib" "$F/exinc"
  printf '#!/bin/sh\necho "SWIG Version 2.0.12"\n' > "$F/bin/swig"
  ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$F/lib/libhdf5.so"
  ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$F/lib/libhdf5_hl.so"
  cat > "$F/bin/h5pcc" <<H5
#!/bin/sh
if [ "\$1" = "-show" ]; then shift; echo "mpicc -I/opt/truchas-tpl/include -L$F/lib -L/opt/truchas-tpl/lib -lhdf5_hl -lhdf5 -lm -ldl \$*"; exit 0; fi
exec mpicc -I/opt/truchas-tpl/include "\$@" -L$F/lib -L/opt/truchas-tpl/lib -lhdf5_hl -lhdf5 -lm -ldl
H5
  chmod +x "$F/bin/swig" "$F/bin/h5pcc"
  sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' /opt/truchas-tpl/include/exodusII.h > "$F/exinc/exodusII.h"
}

compat_patch_tree() {
  # $1 = copy of the source tree (modified in place)
  local S="$1" D T M TM HX F
  D=$S/src/packages/danu/src
  T=$S/src/truchas
  sed -i 's/^hid_t danu_link_create_/herr_t danu_link_create_/' $D/link.c
  sed -i 's/^ *hid_t danu_data_read_int(/herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings/herr_t danu_data_read_strings/' $D/dataset.c
  sed -i 's/^hid_t mesh_create_coordinates(/herr_t mesh_create_coordinates(/; s/^herr_t mesh_create_connectivity(/hid_t mesh_create_connectivity(/' $D/mesh.c
  sed -i "s/call params%get('cmu', this%cmu, 0.05_r8)/call params%get('cmu', this%cmu, default=0.05_r8)/; s/call params%get('ke fraction', this%ke_fraction, 0.1_r8)/call params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" $T/flow/algebraic_turb_model_type.F90
  M=$T/distributed_mesh/mesh_manager.F90
  if ! grep -q "am_box" $M; then
    perl -0pi -e 's/(    type\(simpl_mesh\), pointer :: smesh\n)/$1    type(any_mesh) :: am_box\n/; s/call plist%set \(\x27mesh\x27, any_mesh\(smesh\)\)/am_box%mesh => smesh; call plist%set (\x27mesh\x27, am_box)/; s/call plist%set \(\x27mesh\x27, any_mesh\(umesh\)\)/am_box%mesh => umesh; call plist%set (\x27mesh\x27, am_box)/' $M
  fi
  TM=$T/flow/turbulence_models.F90
  if ! grep -q "terrmsg" $TM; then
    perl -0pi -e 's/(    logical ::off_\n)/$1    character(:), allocatable :: terrmsg\n/; s/call pp%get\(\x27type\x27, model, stat=stat\)/call pp%get(\x27type\x27, model, stat=stat, errmsg=terrmsg)/' $TM
  fi
  HX=$T/solver/hypre_ext.c
  if ! grep -q "HYPRE_Initialized" $HX; then
    perl -0pi -e 's/(HYPRE_Ext_IJMatrixCreate\(int ilower, int iupper, int jlower, int jupper, HYPRE_IJMatrix \*matrix\)\n\{\n  int ierr;\n)/$1  if (!HYPRE_Initialized()) HYPRE_Init();\n/; s/(HYPRE_Ext_IJVectorCreate\(int jlower, int jupper, HYPRE_IJVector \*vector\)\n\{\n  int ierr;\n)/$1  if (!HYPRE_Initialized()) HYPRE_Init();\n/' $HX
  fi
  # gfortran-11 miscompiles intrinsic assignment of arrays of boxes with polymorphic
  # allocatable components (shallow copy -> double free). Rewrite the common
  # "grow a box array" idioms into explicit deep copies.
  for F in $(grep -rl --include=*.F90 "%farray" $T); do
    perl -0pi -e 's/^([ \t]*)([\w%]+%farray)\(:size\((\w+)\)\)[ \t]*=[ \t]*\3[ \t]*$/$1block\n$1  integer :: cmpt_i\n$1  do cmpt_i = 1, size($3)\n$1    if (allocated($2(cmpt_i)%f)) deallocate($2(cmpt_i)%f)\n$1    if (allocated($3(cmpt_i)%f)) allocate($2(cmpt_i)%f, source=$3(cmpt_i)%f)\n$1  end do\n$1end block/mg; s/^([ \t]*)([\w%]+%farray\([^()\n]*(?:\([^()\n]*\))?[^()\n]*\))%f[ \t]*=[ \t]*(\w+)[ \t]*$/$1if (allocated($2%f)) deallocate($2%f)\n$1allocate($2%f, source=$3)/mg' $F
  done
}

compat_configure() {
  # $1 = patched source copy, $2 = build dir, $3 = fake tools dir
  local S="$1" B="$2" F="$3" PRE=()
  [ -f "$S/config/gcc-opt.cmake" ] && PRE=(-C "$S/config/gcc-opt.cmake")
  cmake -S "$S" -B "$B" -G "Unix Makefiles" "${PRE[@]}" -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release -DTRUCHAS_TPL_DIR=/opt/truchas-tpl -DCMAKE_PREFIX_PATH=/opt/truchas-tpl \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DPYTHON_INCLUDE_DIR="$F/inc" -DPYTHON_LIBRARY=/usr/lib/x86_64-linux-gnu/libpython3.10.so.1 \
    -DNUMPY_INCLUDE_DIRS=/usr/lib/python3/dist-packages/numpy/core/include -DNUMPY_VERSION=1.21.5 \
    -DSWIG_DIR="$F" -DSWIG_VERSION=2.0.12 -DSWIG_EXECUTABLE="$F/bin/swig" \
    -DHDF5_C_COMPILER_EXECUTABLE="$F/bin/h5pcc" -DHDF5_IS_PARALLEL=ON \
    -DEXODUS_LIBRARY=/opt/truchas-tpl/lib/libexodus.so -DEXODUS_INCLUDE_DIR="$F/exinc" \
    "-DCMAKE_Fortran_FLAGS=-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -std=legacy" \
    -DCMAKE_C_FLAGS=-DH5_USE_18_API
}
# ---- end compatibility layer ----

echo "verify: copying source tree"
mkdir -p "$SCRATCH/src" "$SCRATCH/build" "$SCRATCH/fake" "$SCRATCH/runs"
( cd "$TSRC" && tar --exclude=.git --exclude=./install --exclude=./build -cf - . ) | ( cd "$SCRATCH/src" && tar -xf - ) || fail "copy failed"
compat_setup_tools "$SCRATCH/fake"
compat_patch_tree "$SCRATCH/src"
echo "verify: configuring"
compat_configure "$SCRATCH/src" "$SCRATCH/build" "$SCRATCH/fake" > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "verify: building truchas_exe"
( cd "$SCRATCH/build" && make -j"$(getconf _NPROCESSORS_ONLN)" truchas_exe ) > "$SCRATCH/build.log" 2>&1 || { grep -B5 -A5 -E "Error|error:" "$SCRATCH/build.log" | head -80; fail "build failed"; }
BIN=""
for c in "$SCRATCH"/build/src/truchas/t-*; do [ -f "$c" ] && [ -x "$c" ] && BIN="$c"; done
[ -n "$BIN" ] || fail "truchas executable not found"
echo "verify: binary $BIN"

DK="$SCRATCH/decks"; mkdir -p "$DK"
cat > "$DK/mesh1a.gen.gz.b64" <<'VERIFY_EOF'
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
KdHzScq/AZ4WP7fQWwAA
VERIFY_EOF
cat > "$DK/mesh1a-roty.gen.gz.b64" <<'VERIFY_EOF'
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
VERIFY_EOF
base64 -d "$DK/mesh1a.gen.gz.b64" | gunzip > "$DK/mesh1a.gen"
base64 -d "$DK/mesh1a-roty.gen.gz.b64" | gunzip > "$DK/mesh1a-roty.gen"
cat > "$DK/pf1a.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
/

&FLOW
  inviscid = .false.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

Inlet pressure
&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  condition = 'pressure dirichlet'
  data_constant = 3.0
/

Outlet pressure
&FLOW_BC
  name = 'outlet'
  face_set_ids = 2
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

Pipe walls
&FLOW_BC
  name = 'wall'
  face_set_ids = 3
  condition = 'no slip'
/

Using default slip BC
! Symmetry planes
! &FLOW_BC
!   name = 'symmetry'
!   face_set_ids = 4
!   condition = 'slip'
! /

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF
cat > "$DK/pf1c.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a-roty.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
/

&FLOW
  inviscid = .false.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

Inlet pressure
&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  condition = 'pressure dirichlet'
  data_constant = 3.0
/

Outlet pressure
&FLOW_BC
  name = 'outlet'
  face_set_ids = 2
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

Pipe walls
&FLOW_BC
  name = 'wall'
  face_set_ids = 3
  condition = 'no slip'
/


&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF
cat > "$DK/pf1cx.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a-roty.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
/

&FLOW
  inviscid = .false.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

Inlet pressure
&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  condition = 'pressure dirichlet'
  data_constant = 3.0
/

Outlet pressure
&FLOW_BC
  name = 'outlet'
  face_set_ids = 2
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

Pipe walls
&FLOW_BC
  name = 'wall'
  face_set_ids = 3
  condition = 'no slip'
/


&FLOW_BC
  name = 'symmetry'
  face_set_ids = 4
  condition = 'slip'
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF
cat > "$DK/turn.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
/

&FLOW
  inviscid = .true.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  condition = 'velocity dirichlet'
  data_constant = 1.0, 0.0, 0.0
/

&FLOW_BC
  name = 'inlet_p'
  face_set_ids = 1
  condition = 'pressure neumann'
/

&FLOW_BC
  name = 'top'
  face_set_ids = 3
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF
cat > "$DK/turnx.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
/

&FLOW
  inviscid = .true.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

&FLOW_BC
  name = 'inlet'
  face_set_ids = 1
  condition = 'velocity dirichlet'
  data_constant = 1.0, 0.0, 0.0
/

&FLOW_BC
  name = 'inlet_p'
  face_set_ids = 1
  condition = 'pressure neumann'
/

&FLOW_BC
  name = 'top'
  face_set_ids = 3
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

&FLOW_BC
  name = 'walls'
  face_set_ids = 2, 4
  condition = 'slip'
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF
cat > "$DK/box.inp" <<'VERIFY_EOF'
2D PIPE FLOW
------------
Simple viscous flow through a 2D pipe of length L. Constant pressure p1 at one
end, p2 at the other. No-slip BC along the walls of the pipe. Extend uniformly
in the z direction (3 cells thick) with free-slip BC on the z=const boundaries.
Solution is symmetric across the mid-plane of the pipe, so solve in one half
only with free-slip BC on the symmetry plane.

At steady state the axial velocity U is a function of the coordinate across the
width of the pipe, with U'' = (p2-p1)/(2*mu*L).

If width of the pipe is 2, -1 <= y <= 1, p1 = 3, p2 = 0, mu = 3, L = 1, then
U(y) = (1 - y^2)/2, and maximum axial velocity along axis is 1/2.

&MESH mesh_file = 'mesh1a.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

Hack to hit the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  body_force_density = 0.0, -2.0, 0.0
/

&FLOW
  inviscid = .false.
  courant_number = 0.5
  viscous_number = 0.3333333
  viscous_implicitness = 0.5
/

&FLOW_VISCOUS_SOLVER
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/ 

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/

&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/

&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0  ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
VERIFY_EOF

run_case() {
  local name=$1 d="$SCRATCH/runs/$1"
  rm -rf "$d"; mkdir -p "$d"
  cp "$DK/$name.inp" "$DK/mesh1a.gen" "$DK/mesh1a-roty.gen" "$d/"
  ( cd "$d" && timeout 600 mpirun -np 4 "$BIN" "$name.inp" > run.log 2>&1 )
  local rc=$?
  if [ $rc -ne 0 ] || [ ! -f "$d/${name}_output/${name}.h5" ]; then
    echo "verify: case $name: truchas run failed (rc=$rc)"
    grep -E "FATAL|PANIC|Assertion|terminated" "$d/run.log" | head -5
    return 1
  fi
  return 0
}

STATUS=0
for c in pf1a pf1c pf1cx turn turnx box; do
  echo "verify: running $c"
  run_case $c || STATUS=1
done
[ $STATUS -eq 0 ] || fail "one or more simulations failed"

"$PY" - "$SCRATCH/runs" <<'PYEOF'
import sys, math
import numpy as np, h5py
R = sys.argv[1]
def load(name):
    f = h5py.File('%s/%s/%s_output/%s.h5' % (R, name, name, name), 'r')
    s = f['Simulations/MAIN/Series Data']
    last = sorted(s.keys(), key=lambda k: int(k.split()[1]))[-1]
    g = s[last]
    t = float(g.attrs['time'])
    c = g['CENTROID'][()]; v = g['Z_VC'][()]; p = g['Z_P'][()]
    o = np.lexsort((c[:, 2], c[:, 1], c[:, 0]))
    return t, c[o], v[o], p[o]
ok = True
def check(cond, msg):
    global ok
    print(('  ok   ' if cond else '  FAIL ') + msg)
    ok = ok and bool(cond)

# 1. pipe-flow-1a deck without the symmetry-plane FLOW_BC: analytic Poiseuille profile
t, c, v, p = load('pf1a')
check(abs(t - 1.5) < 1e-8, 'pf1a reached t=1.5 (t=%g)' % t)
ex = abs(v[:, 0] - (1 - c[:, 1]**2) / 2).max()
check(ex < 1.3e-3, 'pf1a x-velocity vs analytic: %.3e < 1.3e-3' % ex)
check(abs(v[:, 1]).max() < 5e-11 and abs(v[:, 2]).max() < 5e-11,
      'pf1a y/z velocity ~ 0: %.3e %.3e' % (abs(v[:, 1]).max(), abs(v[:, 2]).max()))

# 2./3. default-vs-explicit equivalence
def equiv(a, b):
    ta, ca, va, pa = load(a); tb, cb, vb, pb = load(b)
    check(abs(ta - 1.5) < 1e-8 and abs(tb - 1.5) < 1e-8, '%s/%s reached t=1.5' % (a, b))
    check(ca.shape == cb.shape and abs(ca - cb).max() < 1e-12, '%s/%s same mesh' % (a, b))
    vs = max(abs(vb).max(), 1e-3); ps = max(abs(pb).max(), 1e-3)
    dv = abs(va - vb).max(); dp = abs(pa - pb).max()
    check(dv <= 1e-7 * vs + 1e-12, '%s vs %s velocity: max diff %.3e (scale %.3e)' % (a, b, dv, vs))
    check(dp <= 1e-7 * ps + 1e-12, '%s vs %s pressure: max diff %.3e (scale %.3e)' % (a, b, dp, ps))
equiv('pf1c', 'pf1cx')
equiv('turn', 'turnx')

# 4. closed box, no FLOW_BC at all: hydrostatic rest state
t, c, v, p = load('box')
check(abs(t - 1.5) < 1e-8, 'box reached t=1.5 (t=%g)' % t)
check(abs(v).max() < 1e-8, 'box velocity ~ 0: %.3e' % abs(v).max())
A = np.c_[np.ones(len(p)), c]
co = np.linalg.lstsq(A, p, rcond=None)[0]
res = abs(A @ co - p).max()
check(abs(co[1]) < 1e-6 and abs(co[2] + 2.0) < 1e-6 and abs(co[3]) < 1e-6 and res < 1e-6,
      'box pressure hydrostatic: grad=(%.3e, %.6f, %.3e) resid %.3e' % (co[1], co[2], co[3], res))
sys.exit(0 if ok else 1)
PYEOF
[ $? -eq 0 ] || fail "behavioural checks failed"
echo PASS
exit 0
