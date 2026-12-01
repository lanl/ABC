#!/bin/bash
# Hidden verifier: FLOW namelist FISCHER_DIM (replaces FLOW_CORRECTOR FISCHER_HISTORY)
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

# ---------------------------------------------------------------------------
# 1. Copy the tree to scratch and apply build-porting shims needed for the
#    modern compiler/TPL stack in this image (unrelated to the task).
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude '.git' --exclude 'build' --exclude 'install' "$SRC/" "$TREE/"

cat > "$SCRATCH/port.py" <<'PYEOF'
import sys, os, re
root = sys.argv[1]
def edit(rel, pairs, regex=False):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        return
    t = open(p, errors='surrogateescape').read()
    for a, b in pairs:
        if regex:
            t = re.sub(a, b, t, flags=re.M)
        else:
            t = t.replace(a, b)
    open(p, 'w', errors='surrogateescape').write(t)

edit('CMakeLists.txt', [
    (r'^\s*find_package\(Exodus\s+"514"\)', 'find_package(Exodus)'),
    (r'^\s*find_package\(SWIG\)', 'set(SWIG_FOUND TRUE)\nset(SWIG_VERSION 2.0)'),
    (r'^\s*find_package\(NumPy\)', ''),
    (r'^\s*add_subdirectory\(test\)', ''),
], regex=True)
edit('src/CMakeLists.txt', [
    (r'^\s*add_subdirectory\(tools\)', ''),
    (r'^\s*add_subdirectory\(python\)', ''),
], regex=True)
edit('src/packages/danu/src/CMakeLists.txt', [
    (r'^(\s*)add_subdirectory\(python\)', r'\1#'),
], regex=True)
edit('src/packages/danu/src/danu_dataset.h', [
    (r'^herr_t danu_data_read_int\(', 'hid_t danu_data_read_int('),
    (r'^herr_t danu_data_read_strings\(', 'hid_t danu_data_read_strings('),
    (r'^herr_t danu_data_read_strings2\(', 'hid_t danu_data_read_strings2('),
], regex=True)
edit('src/packages/danu/src/danu_link.h', [
    (r'^herr_t danu_link_create_', 'hid_t danu_link_create_'),
], regex=True)
edit('src/packages/danu/src/danu_mesh.h', [
    (r'^herr_t mesh_create_coordinates\(', 'hid_t mesh_create_coordinates('),
    (r'^hid_t\s+mesh_create_connectivity\(', 'herr_t mesh_create_connectivity('),
], regex=True)
edit('src/truchas/distributed_mesh/mesh_manager.F90', [
    ("call plist%set ('mesh', any_mesh(smesh))", "block; type(any_mesh) :: am; am%mesh => smesh; call plist%set ('mesh', am); end block"),
    ("call plist%set ('mesh', any_mesh(umesh))", "block; type(any_mesh) :: am; am%mesh => umesh; call plist%set ('mesh', am); end block"),
    ("call plist%set ('mesh', any_mesh())", "block; type(any_mesh) :: am; call plist%set ('mesh', am); end block"),
])
edit('src/truchas/flow/algebraic_turb_model_type.F90', [
    ("params%get('cmu', this%cmu, 0.05_r8)", "params%get('cmu', this%cmu, default=0.05_r8)"),
    ("params%get('ke fraction', this%ke_fraction, 0.1_r8)", "params%get('ke fraction', this%ke_fraction, default=0.1_r8)"),
])
edit('src/truchas/flow/turbulence_models.F90', [
    ("    call pp%get('type', model, stat=stat)\n", "    stat = 1\n    if (pp%is_parameter('type')) call pp%get('type', model, stat=stat)\n"),
])
p = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(p):
    t = open(p).read()
    if 'HYPRE_Init()' not in t:
        t = t.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\nstatic void lanl_hypre_init(void) { static int done = 0; if (!done) { HYPRE_Init(); done = 1; } }\n', 1)
        t = t.replace('  ierr = HYPRE_IJMatrixCreate(', '  lanl_hypre_init();\n  ierr = HYPRE_IJMatrixCreate(')
        t = t.replace('  ierr = HYPRE_IJVectorCreate(', '  lanl_hypre_init();\n  ierr = HYPRE_IJVectorCreate(')
        open(p, 'w').write(t)
os.makedirs(os.path.join(root, 'config'), exist_ok=True)
open(os.path.join(root, 'config', 'linux-gcc.cmake'), 'w').write('''set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "Fortran compile flags")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "C compile flags")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1.0 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE PATH "")
set(HDF5_C_COMPILER_EXECUTABLE /opt/truchas-tpl/bin/h5pcc CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
PYEOF
python3 "$SCRATCH/port.py" "$TREE" || fail "porting shim failed"

# ---------------------------------------------------------------------------
# 2. Configure and build the Truchas executable.
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

if ! /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1; then
  tail -40 "$SCRATCH/configure.log"; fail "configure failed"
fi
if ! /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build1.log" 2>&1; then
  tail -40 "$SCRATCH/build1.log"; fail "build (pgslib) failed"
fi
if ! /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build2.log" 2>&1; then
  grep -A20 '^FAILED' "$SCRATCH/build2.log" | head -80; fail "build (truchas) failed"
fi

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"
echo "built: $EXE"

MPIRUN=(mpirun -np 1)
if [[ $(id -u) -eq 0 ]]; then MPIRUN=(mpirun --allow-run-as-root -np 1); fi

# ---------------------------------------------------------------------------
# 3. Test decks (2D viscous pipe flow; ~1 s each).
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run"
mkdir -p "$RUN"
MESH="$TREE/test/pipe-flow/mesh1a.gen"
[[ -f "$MESH" ]] || fail "mesh file test/pipe-flow/mesh1a.gen missing"
cp "$MESH" "$RUN/mesh1a.gen"

make_deck() {
  # $1 = deck name, $2 = extra FLOW lines, $3 = extra FLOW_CORRECTOR lines
  cat > "$RUN/$1.inp" <<EOF
&MESH mesh_file = 'mesh1a.gen'/

&OUTPUTS
  output_t = 0.0, 1.5
  output_dt = 1.5
/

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
$2
/

&FLOW_PREDICTOR
  rel_tol = 1.0e-10
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
  logging_level = 1
/

&FLOW_CORRECTOR
  rel_tol = 0.0
  abs_tol = 1.0e-10
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
  logging_level = 1
$3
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
  condition = 'pressure dirichlet'
  data_constant = 3.0
/

&FLOW_BC
  name = 'outlet'
  face_set_ids = 2
  condition = 'pressure dirichlet'
  data_constant = 0.0
/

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
  density          = 1.0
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
EOF
}

# run_deck NAME -> sets RC; log at $RUN/NAME_output/NAME.log
run_deck() {
  local name=$1
  rm -rf "$RUN/${name}_output"
  set +e
  ( cd "$RUN" && timeout 600 "${MPIRUN[@]}" "$EXE" "$name.inp" ) > "$RUN/$name.stdout" 2>&1
  RC=$?
  set -e
}

completed() {
  local name=$1
  [[ $RC -eq 0 ]] && grep -qi "terminated normally" "$RUN/$name.stdout" "$RUN/${name}_output/$name.log" 2>/dev/null
}

# Signature of the pressure-projection solve history: iteration counts per solve.
signature() {
  local log="$RUN/$1_output/$1.log"
  grep 'projection solve' "$log" | sed -E 's/.*projection solve:[[:space:]]*//' \
    | awk '{gsub(/[(),]/," "); print $1, $3}' > "$RUN/$1.sig"
  [[ -s "$RUN/$1.sig" ]] || return 1
  md5sum < "$RUN/$1.sig" | awk '{print $1}'
}

declare -A SIG
for case in default d0 d1 d3 d6; do
  case $case in
    default) make_deck default "" "" ;;
    d0) make_deck d0 "  fischer_dim = 0" "" ;;
    d1) make_deck d1 "  fischer_dim = 1" "" ;;
    d3) make_deck d3 "  fischer_dim = 3" "" ;;
    d6) make_deck d6 "  fischer_dim = 6" "" ;;
  esac
  run_deck $case
  if ! completed $case; then
    tail -30 "$RUN/$case.stdout"
    fail "deck '$case' did not run to normal completion"
  fi
  SIG[$case]="$(signature $case)" || fail "no projection solve diagnostics in '$case' log"
  echo "$case: $(wc -l < "$RUN/$case.sig") projection solves, signature ${SIG[$case]}"
done

# Unset fischer_dim must behave exactly like the built-in default of 6.
[[ "${SIG[default]}" == "${SIG[d6]}" ]] || fail "fischer_dim=6 differs from default (default must be 6)"
# The user value must actually take effect.
[[ "${SIG[d0]}" != "${SIG[default]}" ]] || fail "fischer_dim=0 has no effect (value not used)"
[[ "${SIG[d3]}" != "${SIG[default]}" ]] || fail "fischer_dim=3 has no effect (value not used)"
[[ "${SIG[d1]}" != "${SIG[default]}" ]] || fail "fischer_dim=1 has no effect (value not used)"
[[ "${SIG[d0]}" != "${SIG[d3]}" && "${SIG[d0]}" != "${SIG[d1]}" && "${SIG[d1]}" != "${SIG[d3]}" ]] \
  || fail "distinct fischer_dim values produce identical solver histories"

# Negative fischer_dim must be a fatal input error.
make_deck neg "  fischer_dim = -1" ""
run_deck neg
if completed neg; then fail "fischer_dim=-1 was accepted"; fi
[[ $RC -ne 0 ]] || fail "fischer_dim=-1 did not produce a non-zero exit"
echo "neg: rejected (rc=$RC)"

# FISCHER_HISTORY must no longer be accepted in FLOW_CORRECTOR.
make_deck hist "" "  fischer_history = 3"
run_deck hist
if completed hist; then fail "fischer_history in FLOW_CORRECTOR still accepted"; fi
[[ $RC -ne 0 ]] || fail "fischer_history in FLOW_CORRECTOR did not produce a non-zero exit"
echo "hist: rejected (rc=$RC)"

echo PASS
