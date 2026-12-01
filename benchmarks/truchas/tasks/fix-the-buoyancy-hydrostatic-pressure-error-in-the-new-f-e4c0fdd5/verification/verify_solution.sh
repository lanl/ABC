#!/bin/bash
# Hidden verifier: buoyancy with relative "density deviation" in the new flow solver.
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas/flow" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas/flow" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
COPY="$SCRATCH/src"
BUILD="$SCRATCH/build"
RUN="$SCRATCH/run"
mkdir -p "$COPY" "$BUILD" "$RUN"

fail() { echo "$*"; echo FAIL; exit 1; }

# ---- 1. Regression-test registration check -------------------------------
CML="$SRC/test/CMakeLists.txt"
[[ -f "$CML" ]] || fail "test/CMakeLists.txt missing"
H10=$(python3 - "$CML" <<'PYEOF'
import re, sys
s = open(sys.argv[1]).read()
s = "\n".join(l.split('#', 1)[0] for l in s.splitlines())
for m in re.finditer(r'add_pytruchas_test\s*\(([^)]*)\)', s, re.S):
    toks = m.group(1).split()
    if toks and toks[0] == 'hydrostatic-10':
        print('DISABLED' if 'NOT_WORKING' in toks else 'OK')
        break
else:
    print('MISSING')
PYEOF
)
echo "hydrostatic-10 registration: $H10"
[[ "$H10" == "OK" ]] || fail "hydrostatic-10 regression test is not registered as an enabled test"

# ---- 2. Private copy + build-compatibility adjustments for this container --
tar -C "$SRC" --exclude=.git -cf - . | tar -C "$COPY" -xf -
cat > "$SCRATCH/compat.py" <<'COMPAT_EOF'
import os, re, sys
root = sys.argv[1]
def P(rel): return os.path.join(root, rel)
def edit(rel, fn):
    p = P(rel)
    if not os.path.isfile(p): return
    s = open(p).read(); t = fn(s)
    if t != s: open(p, 'w').write(t)
def sub(pat, rep, flags=re.M):
    return lambda s: re.sub(pat, rep, s, flags=flags)

open(P('config/linux-gcc.cmake'), 'w').write('''
set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -ffp-contract=off" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -fcommon -ffp-contract=off" CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/include CACHE STRING "")
''')
edit('CMakeLists.txt', lambda s: re.sub(r'^find_package\(PythonLibs REQUIRED\)', '#&', s, flags=re.M))
edit('CMakeLists.txt', lambda s: s.replace('find_package(PythonLibs REQUIRED)', '#find_package(PythonLibs REQUIRED)', 1) if not re.search(r'^#find_package\(PythonLibs', s, re.M) else s)
edit('CMakeLists.txt', sub(r'^find_package\(Exodus "\d+"\)', 'find_package(Exodus)'))
edit('CMakeLists.txt', sub(r'^(\s*message\(FATAL_ERROR "Could NOT find a suitable swig executable"\))', r'#\1'))
edit('CMakeLists.txt', sub(r'^add_subdirectory\(test\)', '#add_subdirectory(test)'))
edit('src/CMakeLists.txt', sub(r'^add_subdirectory\((tools|python)\)', r'#add_subdirectory(\1)'))
edit('src/packages/danu/CMakeLists.txt', sub(r'^set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)'))
def danu_hdr(s):
    for f in ['danu_data_read_int','danu_data_read_strings','danu_data_read_strings2',
              'danu_link_create_soft','danu_link_create_hard','danu_link_create_external',
              'mesh_create_coordinates','mesh_create_connectivity']:
        s = re.sub(r'^herr_t(\s+)%s\(' % f, r'hid_t\1%s(' % f, s, flags=re.M)
    return s
for h in ['danu_dataset.h','danu_link.h','danu_mesh.h','mesh.c']:
    edit('src/packages/danu/src/' + h, danu_hdr)
edit('src/packages/ubiksolve/src/CMakeLists.txt',
     lambda s: s if 'target_link_libraries(ubiksolve pgslib_fe)' in s else
     s.replace('add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)',
               'add_dependencies(ubiksolve ProcessUbikSrcFiles pgslib_fe)\ntarget_link_libraries(ubiksolve pgslib_fe)'))
edit('src/truchas/flow/algebraic_turb_model_type.F90',
     sub(r"(%get\('(cmu|ke fraction)',\s*this%\w+,\s*)([0-9.]+_r8\))", r'\1default=\3'))
def mm(s):
    if 'any_mesh(smesh)' not in s and 'any_mesh(umesh)' not in s: return s
    s = s.replace('    type(simpl_mesh), pointer :: smesh\n', '    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: amesh__\n', 1)
    s = re.sub(r"^(\s*)call plist%set \('mesh', any_mesh\((\w+)\)\)", r"\1amesh__%mesh => \2\n\1call plist%set ('mesh', amesh__)", s, flags=re.M)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
def errm(s):
    if 'stat=stat)' not in s: return s
    s = re.sub(r'^(\s*)integer :: stat\n', r'\1integer :: stat\n\1character(:), allocatable :: pl_errmsg__\n', s, flags=re.M)
    s = re.sub(r'(%get\([^\n]*?), stat=stat\)', r'\1, stat=stat, errmsg=pl_errmsg__)', s)
    return s
edit('src/truchas/flow/turbulence_models.F90', errm)
edit('src/truchas/flow/flow_bc_factory_type.F90', errm)
def hyp(s):
    if 'HYPRE_Initialize()' in s: return s
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
    return s
edit('src/truchas/solver/hypre_ext.c', hyp)
edit('src/truchas/setup/initialize/init_module.F90',
     sub(r'^(\s*eps = )2\*epsilon\(1\.0_r8\)', r'\g<1>100*epsilon(1.0_r8)'))
COMPAT_EOF
python3 "$SCRATCH/compat.py" "$COPY" || fail "compat adjustments failed"

export TRUCHAS_SOURCE_DIR="$COPY"
export TRUCHAS_BUILD_DIR="$BUILD"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

if ! /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1; then
  tail -40 "$SCRATCH/configure.log"
  fail "configure failed"
fi
if ! /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1; then
  grep -E "FAILED|Error" "$SCRATCH/build.log" | head -40 || true
  fail "build failed"
fi
EXE=""
for c in "$BUILD"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"
echo "built: $(basename "$EXE")"

# ---- 3. Input decks and mesh ---------------------------------------------
base64 -d > "$RUN/mesh2.gen.gz" <<'MESH_EOF'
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
cg9ycEfWABuxJmj3HyWTb84ooQAA
MESH_EOF
gunzip "$RUN/mesh2.gen.gz"
cat > "$RUN/caseA.inp" <<'DECK_EOF'
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  mesh_file = 'mesh2.gen'
/
&PHYSICS
  flow = .true.
  heat_transport = .true.
  body_force_density = 0.0, -1.0, 0.0
/
&FLOW
  inviscid = .true.
  courant_number = 0.5
/
&FLOW_CORRECTOR
  rel_tol = 0.0
  abs_tol = 1.0e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = 'cg'
/
&NUMERICS
  dt_constant = 0.125
/
&FLOW_BC
  name = 'all sides'
  face_set_ids = 1, 2, 3, 4, 5
  condition = 'slip'
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&DS_BOUNDARY_CONDITION
 name = 'top'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 4
 data_constant = 2.0
/
&DS_BOUNDARY_CONDITION
 name = 'bottom'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 3
 data_constant = 1.0
/
&DS_BOUNDARY_CONDITION
 name = 'sides'
 variable = 'temperature'
 condition = 'flux'
 face_set_ids = 1, 2, 5
 data_constant = 0.0
/
&FUNCTION
 name = 'init-temp'
 type = 'polynomial'
 poly_coefficients = 1.5, 0.1
 poly_exponents(:,1) = 0, 0, 0
 poly_exponents(:,2) = 0, 1, 0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 2
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = 2.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_function(4) = 'drho-water'
/
&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
&FUNCTION
  name = 'drho-water'
  type = 'polynomial'
  poly_coefficients = -0.5
  poly_exponents(1,:) = 1
  poly_refvars = 1.5
/
DECK_EOF
cat > "$RUN/caseB.inp" <<'DECK_EOF'
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  mesh_file = 'mesh2.gen'
/
&PHYSICS
  flow = .true.
  heat_transport = .false.
  body_force_density = 0.0, -1.0, 0.0
/
&FLOW
  inviscid = .true.
  courant_number = 0.5
/
&FLOW_CORRECTOR
  rel_tol = 0.0
  abs_tol = 1.0e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = 'cg'
/
&NUMERICS
  dt_constant = 0.125
/
&FLOW_BC
  name = 'all sides'
  face_set_ids = 1, 2, 3, 4, 5
  condition = 'slip'
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&DS_BOUNDARY_CONDITION
 name = 'top'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 4
 data_constant = 2.0
/
&DS_BOUNDARY_CONDITION
 name = 'bottom'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 3
 data_constant = 1.0
/
&DS_BOUNDARY_CONDITION
 name = 'sides'
 variable = 'temperature'
 condition = 'flux'
 face_set_ids = 1, 2, 5
 data_constant = 0.0
/
&FUNCTION
 name = 'init-temp'
 type = 'polynomial'
 poly_coefficients = 1.5, 0.1
 poly_exponents(:,1) = 0, 0, 0
 poly_exponents(:,2) = 0, 1, 0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 2
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&MATERIAL
  material_name    = 'fluid'
  material_number  = 1
  density          = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'fluid'
  property_name(1) = 'density',       property_constant(1) = 3.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_function(4) = 'drho-fluid'
/
&MATERIAL_SYSTEM
  name = 'fluid'
  phases = 'fluid'
/
&FUNCTION
  name = 'drho-fluid'
  type = 'polynomial'
  poly_coefficients = -0.4
  poly_exponents(1,:) = 1
  poly_refvars = 1.5
/
DECK_EOF
cat > "$RUN/caseC.inp" <<'DECK_EOF'
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  mesh_file = 'mesh2.gen'
/
&PHYSICS
  flow = .true.
  heat_transport = .true.
  body_force_density = 0.0, -1.0, 0.0
/
&FLOW
  inviscid = .true.
  courant_number = 0.5
/
&FLOW_CORRECTOR
  rel_tol = 0.0
  abs_tol = 1.0e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = 'cg'
/
&NUMERICS
  dt_constant = 0.125
/
&FLOW_BC
  name = 'all sides'
  face_set_ids = 1, 2, 3, 4, 5
  condition = 'slip'
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&DS_BOUNDARY_CONDITION
 name = 'top'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 4
 data_constant = 2.0
/
&DS_BOUNDARY_CONDITION
 name = 'bottom'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 3
 data_constant = 1.0
/
&DS_BOUNDARY_CONDITION
 name = 'sides'
 variable = 'temperature'
 condition = 'flux'
 face_set_ids = 1, 2, 5
 data_constant = 0.0
/
&FUNCTION
 name = 'init-temp'
 type = 'polynomial'
 poly_coefficients = 1.5, 0.1
 poly_exponents(:,1) = 0, 0, 0
 poly_exponents(:,2) = 0, 1, 0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 2
  material_number = 2
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&MATERIAL
  material_name    = 'heavy'
  material_number  = 1
  density          = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'heavy'
  property_name(1) = 'density',       property_constant(1) = 4.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_function(4) = 'drho-heavy'
/
&MATERIAL_SYSTEM
  name = 'heavy'
  phases = 'heavy'
/
&FUNCTION
  name = 'drho-heavy'
  type = 'polynomial'
  poly_coefficients = -0.3
  poly_exponents(1,:) = 1
  poly_refvars = 1.5
/
&MATERIAL
  material_name    = 'light'
  material_number  = 2
  density          = 1.0
/
&PHASE
  name = 'light'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_function(4) = 'drho-light'
/
&MATERIAL_SYSTEM
  name = 'light'
  phases = 'light'
/
&FUNCTION
  name = 'drho-light'
  type = 'polynomial'
  poly_coefficients = -0.6
  poly_exponents(1,:) = 1
  poly_refvars = 1.5
/
DECK_EOF
cat > "$RUN/caseD.inp" <<'DECK_EOF'
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  mesh_file = 'mesh2.gen'
/
&PHYSICS
  flow = .true.
  heat_transport = .true.
  body_force_density = 0.0, -1.0, 0.0
/
&FLOW
  inviscid = .true.
  courant_number = 0.5
/
&FLOW_CORRECTOR
  rel_tol = 0.0
  abs_tol = 1.0e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = 'cg'
/
&NUMERICS
  dt_constant = 0.125
/
&FLOW_BC
  name = 'all sides'
  face_set_ids = 1, 2, 3, 4, 5
  condition = 'slip'
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&DS_BOUNDARY_CONDITION
 name = 'top'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 4
 data_constant = 2.0
/
&DS_BOUNDARY_CONDITION
 name = 'bottom'
 variable = 'temperature'
 condition = 'dirichlet'
 face_set_ids = 3
 data_constant = 1.0
/
&DS_BOUNDARY_CONDITION
 name = 'sides'
 variable = 'temperature'
 condition = 'flux'
 face_set_ids = 1, 2, 5
 data_constant = 0.0
/
&FUNCTION
 name = 'init-temp'
 type = 'polynomial'
 poly_coefficients = 1.5, 0.1
 poly_exponents(:,1) = 0, 0, 0
 poly_exponents(:,2) = 0, 1, 0
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 2
  material_number = 1
  velocity = 3*0.0
  temperature_function = 'init-temp'
/
&MATERIAL
  material_name    = 'plain'
  material_number  = 1
  density          = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'plain'
  property_name(1) = 'density',       property_constant(1) = 2.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
/
&MATERIAL_SYSTEM
  name = 'plain'
  phases = 'plain'
/
DECK_EOF
cat > "$SCRATCH/check.py" <<'CHECK_EOF'
import sys, glob, h5py, numpy as np
case, path = sys.argv[1], sys.argv[2]
specs = {
  'caseA': dict(regions=[(None, 2.0, -0.5)], temp=True),
  'caseB': dict(regions=[(None, 3.0, -0.4)], temp=False),
  'caseC': dict(regions=[('lo', 4.0, -0.3), ('hi', 1.0, -0.6)], temp=True),
  'caseD': dict(regions=[(None, 2.0, 0.0)], temp=True),
}
sp = specs[case]
f = h5py.File(path, 'r')
sd = f['Simulations/MAIN/Series Data']
names = sorted(sd.keys(), key=lambda s: int(s.split()[-1]))
if len(names) < 2:
    print('%s: expected 2 output series, found %d' % (case, len(names))); sys.exit(1)
ok = True
for s in names:
    g = sd[s]
    t = float(g.attrs['time'])
    y = g['CENTROID'][:, 1]
    p = g['Z_P'][:]
    v = g['Z_VC'][:]
    if not (np.all(np.isfinite(p)) and np.all(np.isfinite(v))):
        print('%s t=%g: non-finite fields' % (case, t)); ok = False; continue
    for (reg, rho0, a) in sp['regions']:
        if reg is None: m = np.ones_like(y, dtype=bool)
        elif reg == 'lo': m = y < 0
        else: m = y > 0
        yy = y[m]
        # rho(y) = rho0*(1 + a*(T-1.5)), T = 1.5 + y/10, g = -1 in y
        pa = -rho0 * yy - rho0 * a * yy**2 / 20.0
        d = p[m] - pa
        d = d - d.mean()
        err = np.abs(d).max()
        fit = np.polyfit(yy, p[m], 2)
        print('%s t=%g region=%s: max pressure error %.3e; fitted p ~ %.6g y^2 + %.6g y (expected %.6g y^2 + %.6g y)'
              % (case, t, reg or 'all', err, fit[0], fit[1], -rho0 * a / 20.0, -rho0))
        if err > 1e-8: ok = False
    vmax = np.sqrt((v**2).sum(1)).max()
    print('%s t=%g: max |u| = %.3e' % (case, t, vmax))
    if vmax > 1e-10: ok = False
    if sp['temp']:
        T = g['Z_TEMP'][:]
        terr = np.abs(T - (1.5 + y / 10.0)).max()
        print('%s t=%g: max temperature error %.3e' % (case, t, terr))
        if terr > 1e-10: ok = False
sys.exit(0 if ok else 1)
CHECK_EOF

# ---- 4. Run each case on 4 ranks and compare with analytic solution -------
MPIRUN=(mpirun -np 4 --oversubscribe)
if [[ "$(id -u)" == "0" ]]; then MPIRUN+=(--allow-run-as-root); fi
export OMPI_MCA_rmaps_base_oversubscribe=1

status=0
for c in caseA caseB caseC caseD; do
  echo "=== $c ==="
  ( cd "$RUN" && timeout 600 "${MPIRUN[@]}" "$EXE" "$c.inp" > "$c.stdout" 2>&1 ) || {
    tail -20 "$RUN/$c.stdout"; echo "$c: truchas run failed"; status=1; continue; }
  H5="$RUN/${c}_output/$c.h5"
  [[ -f "$H5" ]] || { echo "$c: no output file"; status=1; continue; }
  python3 "$SCRATCH/check.py" "$c" "$H5" || { echo "$c: check failed"; status=1; }
done

[[ $status -eq 0 ]] || fail "one or more hydrostatic buoyancy cases failed"
echo PASS
