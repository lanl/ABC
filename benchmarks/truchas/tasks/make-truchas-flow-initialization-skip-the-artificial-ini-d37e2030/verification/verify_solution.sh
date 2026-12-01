#!/bin/bash
# Hidden verifier: flow initialization with no real (non-void) fluid.
set -euo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "no Truchas source tree at $SRC"

# ---------------------------------------------------------------------------
# 1. Private copy of the tree + toolchain-compatibility shims (the 2019 tree
#    predates the gfortran-11 / HYPRE-2.31 / petaca-25 stack in this image).
#    None of these shims touch the flow code.
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude='.git' --exclude='/build*' --exclude='/install*' "$SRC/" "$TREE/" \
  || fail "could not copy source tree"

python3 - "$TREE" <<'PYEOF' || { echo FAIL; exit 1; }
import os, re, sys
root = sys.argv[1]
def edit(rel, pairs, required=False):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        if required: raise SystemExit("missing " + rel)
        return
    s = open(p).read(); o = s
    for a, b in pairs:
        if a in s: s = s.replace(a, b)
    if s != o: open(p, 'w').write(s)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
with open(cfg, 'w') as f:
    f.write('set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")\n'
            'set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch" CACHE STRING "")\n'
            'set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")\n'
            'set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")\n'
            'set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")\n')

edit('cmake/Modules/FindExodus.cmake',
     [('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')])
edit('src/truchas/utilities/integer_set_type.F90',
     [('procedure, private :: set_add_array', 'procedure :: set_add_array')])
edit('src/truchas/materials/matl_mesh_func_type.F90',
     [('call first%mset%add(matids)', 'call first%mset%set_add_array(matids)'),
      ('call set%add(this%reg(n)%mlist)', 'call set%set_add_array(this%reg(n)%mlist)')])
edit('src/truchas/flow/algebraic_turb_model_type.F90',
     [("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)"),
      ("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)")])
mm = 'src/truchas/distributed_mesh/mesh_manager.F90'
p = os.path.join(root, mm)
if os.path.exists(p):
    s = open(p).read()
    if "any_mesh(smesh)" in s or "any_mesh(umesh)" in s or "any_mesh())" in s:
        s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "lanl_box%mesh => smesh; call plist%set ('mesh', lanl_box)")
        s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "lanl_box%mesh => umesh; call plist%set ('mesh', lanl_box)")
        s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', lanl_box0)")
        s = s.replace("    type(simpl_mesh), pointer :: smesh\n",
                      "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: lanl_box\n", 1)
        s = re.sub(r"(subroutine read_truchas_mesh_namelists \(lun\).*?type\(parameter_list\), pointer :: plist\n)",
                   lambda m: m.group(1) + "    type(any_mesh) :: lanl_box0\n", s, count=1, flags=re.S)
        open(p, 'w').write(s)
hx = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(hx):
    s = open(hx).read()
    if 'lanl_hypre_init' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n',
                      '#include "_hypre_parcsr_ls.h"\n\nstatic void lanl_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
        s = s.replace("{\n  int ierr;\n  ierr = HYPRE_IJMatrixCreate",
                      "{\n  int ierr;\n  lanl_hypre_init();\n  ierr = HYPRE_IJMatrixCreate")
        s = s.replace("{\n  int ierr;\n  ierr = HYPRE_IJVectorCreate",
                      "{\n  int ierr;\n  lanl_hypre_init();\n  ierr = HYPRE_IJVectorCreate")
        open(hx, 'w').write(s)
PYEOF

# Stub scipy (only probed by CMake configure; the checks below use h5py/numpy).
mkdir -p "$SCRATCH/pyshim/scipy"
echo "__version__ = '1.5.0'" > "$SCRATCH/pyshim/scipy/__init__.py"

# Rebuild petaca with the gfortran PR93762 workaround disabled (the prebuilt
# library segfaults on get(..., stat=) without errmsg=).
PETACA_TGZ=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz 2>/dev/null | head -1 || true)
PETACA_LIB=""
if [[ -n "$PETACA_TGZ" ]]; then
  mkdir -p "$SCRATCH/petaca-src"
  tar -xzf "$PETACA_TGZ" -C "$SCRATCH/petaca-src" --strip-components=1
  python3 - "$SCRATCH/petaca-src/src/parameter_list_type.F90" <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("""#ifdef GNU_PR93762
    character(:), allocatable :: errmsg
#else
    character(:), allocatable, intent(out), optional :: errmsg
#endif
    if (present(stat)) then
      stat = 1
#ifdef GNU_PR93762
      errmsg = errmsg_
#else
      if (present(errmsg)) errmsg = errmsg_
#endif""", """    character(:), allocatable, intent(out), optional :: errmsg
    if (present(stat)) then
      stat = 1
      if (present(errmsg)) errmsg = errmsg_""")
open(p, 'w').write(s)
PYEOF
  if cmake -S "$SCRATCH/petaca-src" -B "$SCRATCH/petaca-build" -G Ninja \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
       -DCMAKE_PREFIX_PATH=/opt/truchas-tpl -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF \
       > "$SCRATCH/petaca.log" 2>&1 \
     && cmake --build "$SCRATCH/petaca-build" --parallel "$(getconf _NPROCESSORS_ONLN)" --target petaca \
       >> "$SCRATCH/petaca.log" 2>&1; then
    PETACA_LIB="$SCRATCH/petaca-build/src"
  else
    tail -20 "$SCRATCH/petaca.log"
    fail "could not rebuild petaca compatibility library"
  fi
fi

# ---------------------------------------------------------------------------
# 2. Configure + build the truchas executable.
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export PYTHONPATH="$SCRATCH/pyshim${PYTHONPATH:+:$PYTHONPATH}"

if ! /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1; then
  tail -30 "$SCRATCH/configure.log"; fail "configure failed"
fi
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build-pre.log" 2>&1 || true
build_ok=0
for attempt in 1 2 3 4; do
  if /opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1; then build_ok=1; break; fi
done
if [[ $build_ok != 1 ]]; then
  grep -E "Error|FAILED" -A4 "$SCRATCH/build.log" | head -60
  fail "build failed"
fi

EXE=$(ls "$SCRATCH"/build/src/truchas/t-* 2>/dev/null | while read -r f; do [[ -f $f && -x $f ]] && echo "$f"; done | head -1)
[[ -n "$EXE" ]] || fail "truchas executable not found"
echo "verify: using $EXE"

[[ -n "$PETACA_LIB" ]] && export LD_LIBRARY_PATH="$PETACA_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

# ---------------------------------------------------------------------------
# 3. Input decks.
# ---------------------------------------------------------------------------
CASES="$SCRATCH/cases"
mkdir -p "$CASES"
MESH_FF="$TREE/test/freezing-flow/mesh1.g"
MESH_HS="$TREE/test/hydrostatic/mesh1.gen"
[[ -f $MESH_FF && -f $MESH_HS ]] || fail "test meshes missing"

# Common deck: 3x0.6x0.6 box, flow + heat transport, the whole domain filled
# with an immobile (solid) material, so there is no real fluid at t=0.
write_solid_deck() {  # name, gravity-line, end-temp-after-ramp, output_t, output_dt
  cat > "$CASES/$1.inp" <<EOF
&MESH
  mesh_file = 'mesh1.g'
/
&OUTPUTS
  Output_T = $4
  Output_Dt = $5
/
&PHYSICS
  heat_transport = .true.
  flow = .true.
  $2
/
&FLOW
  inviscid = .true.
  courant_number = 0.25
  vol_track_subcycles = 2
  nested_dissection = .false.
/
&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1.0e-12
  max_ds_iter = 50
  max_amg_iter = 25
  krylov_method = 'cg'
/
&FLOW_BC
  name = 'all'
  type = 'free-slip'
  face_set_ids = 1, 2, 3
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-5
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-5
  max_nlk_itr        = 5
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&NUMERICS
  dt_init = 1.0d-4
  dt_min  = 1.0d-9
  dt_max  = 2.0d-2
  dt_grow = 5.0
/
&THERMAL_BC
  name = 'left end'
  face_set_ids = 1
  type = 'temperature'
  temp_func = 'end-temp'
/
&FUNCTION
 name = 'end-temp'
 type = 'tabular'
 tabular_data(1,:) = 0.0, 0.2, 0.3, 0.4
 tabular_data(2,:) = 1.0, $3, $3, $3
 tabular_interp = 'akima'
/
&THERMAL_BC
  name = 'adiabatic'
  face_set_ids = 2, 3
  type = 'flux'
  flux = 0.0
/
&BODY
  surface_name = 'background'
  material_number = 1
  temperature = 1.0
  velocity = 3*0.0
/
&INTERFACES
  vof_method = 'divide'
/
&MATERIAL
  material_number = 1
  material_name = 'solid'
  immobile = .true.
  density = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'solid'
  property_name(1) = 'density',       property_constant(1) = 4.0
  property_name(2) = 'specific heat', property_constant(2) = 0.25
  property_name(3) = 'conductivity',  property_constant(3) = 5.0
/
&MATERIAL
  material_number = 2
  material_name = 'liquid'
  density = 1.0
/
&PHASE
  name = 'liquid'
  property_name(1) = 'density',       property_constant(1) = 4.0
  property_name(2) = 'specific heat', property_constant(2) = 0.25
  property_name(3) = 'conductivity',  property_constant(3) = 5.0
/
&MATERIAL_SYSTEM
  name = 'water'
  phases = 'solid', 'liquid'
  transition_temps_low = 5.0
  transition_temps_high = 6.0
  latent_heat = 2.0
  smoothing_radius = 0.5
/
EOF
}

write_solid_deck nofluid   ""                                       1.0 "0.0, 0.02" "0.01"
write_solid_deck nofluidg  "body_force_density = -1.0, 0.0, 0.0"    1.0 "0.0, 0.02" "0.01"
write_solid_deck melt      "body_force_density = -1.0, 0.0, 0.0"    9.0 "0.0, 1.0"  "0.5"

# With-fluid regression guard: single fluid at rest under gravity.
cp "$TREE/test/hydrostatic/hydrostatic-1a.inp" "$CASES/hydro.inp" 2>/dev/null \
  || fail "hydrostatic-1a.inp missing"

run_case() {  # dir-name deck np
  local d="$CASES/run_$1_np$3"
  rm -rf "$d"; mkdir -p "$d"
  cp "$CASES/$2.inp" "$d/"
  cp "$MESH_FF" "$d/mesh1.g"
  cp "$MESH_HS" "$d/mesh1.gen"
  ( cd "$d" && timeout 600 mpirun -np "$3" "$EXE" "$2.inp" > run.log 2>&1 )
}

check_h5() {  # dir-name deck mode
  python3 - "$CASES/run_$1" "$2" "$3" <<'PYEOF'
import sys, os, glob
import numpy as np, h5py
d, deck, mode = sys.argv[1:4]
cand = glob.glob(os.path.join(d, deck + "_output", "*.h5"))
if not cand:
    print("no h5 output"); sys.exit(1)
f = h5py.File(cand[0], "r")
sims = f["Simulations"]
sim = sims["MAIN"] if "MAIN" in sims else sims[list(sims.keys())[0]]
series = sim["Series Data"]
recs = []
for k in series.keys():
    g = series[k]
    recs.append((float(g.attrs["time"]), g))
recs.sort(key=lambda r: r[0])
if len(recs) < 2:
    print("too few output series:", len(recs)); sys.exit(1)
nfail = 0
def chk(cond, msg):
    global nfail
    print(("ok   " if cond else "FAIL ") + msg)
    if not cond: nfail += 1
def arr(g, name):
    return np.asarray(g[name][()], dtype=float)

if mode in ("nofluid",):
    for t, g in recs:
        p = arr(g, "Z_P"); v = arr(g, "Z_VC")
        chk(np.all(np.isfinite(p)) and np.max(np.abs(p)) <= 1e-12, "t=%g pressure identically zero (max |p|=%g)" % (t, np.max(np.abs(p))))
        chk(np.all(np.isfinite(v)) and np.max(np.abs(v)) <= 1e-12, "t=%g cell velocity zero (max |u|=%g)" % (t, np.max(np.abs(v))))
        if "Face_Vel" in g:
            fv = arr(g, "Face_Vel")
            chk(np.all(np.isfinite(fv)) and np.max(np.abs(fv)) <= 1e-12, "t=%g face velocity zero" % t)
    chk(abs(recs[-1][0] - 0.02) < 1e-9, "run reached final time (t=%g)" % recs[-1][0])
elif mode == "melt":
    t0, g0 = recs[0]
    p = arr(g0, "Z_P")
    chk(abs(t0) < 1e-12 and np.all(np.isfinite(p)) and np.max(np.abs(p)) <= 1e-12, "initial pressure identically zero")
    chk(abs(recs[-1][0] - 1.0) < 1e-9, "run reached final time (t=%g)" % recs[-1][0])
    melted = False
    for t, g in recs[1:]:
        p = arr(g, "Z_P"); v = arr(g, "Z_VC")
        vof = arr(g, "VOF")
        if vof.ndim == 2 and vof.shape[1] >= 2 and vof[:, 1].sum() > 1.0: melted = True
        chk(np.all(np.isfinite(p)), "t=%g pressure finite" % t)
        chk(np.all(np.isfinite(v)) and np.max(np.abs(v)) <= 1e-8, "t=%g fluid stays at rest (max |u|=%g)" % (t, np.max(np.abs(v))))
    chk(melted, "liquid appeared during the run")
elif mode == "hydro":
    xc = arr(recs[0][1], "CENTROID")
    pex = -2.0 * xc[:, 1]; pex -= pex.mean()
    for t, g in recs:
        p = arr(g, "Z_P"); p = p - p.mean()
        err = np.max(np.abs(p - pex))
        chk(np.isfinite(err) and err <= 1e-9, "t=%g hydrostatic pressure (err=%g)" % (t, err))
    v = arr(recs[-1][1], "Z_VC")
    chk(np.max(np.abs(v)) <= 1e-12, "final velocity zero")
sys.exit(1 if nfail else 0)
PYEOF
}

overall=0
run_and_check() {  # deck np mode
  echo "=== case $1 (np=$2) ==="
  if ! run_case "$1" "$1" "$2"; then
    echo "truchas run failed for $1 (np=$2):"
    grep -E "FATAL|PANIC|Assertion|ERROR|SIGSEGV" "$CASES/run_$1_np$2/run.log" | head -5 || true
    tail -5 "$CASES/run_$1_np$2/run.log" || true
    overall=1; return 0
  fi
  if ! check_h5 "$1_np$2" "$1" "$3"; then overall=1; fi
}

run_and_check nofluid  1 nofluid
run_and_check nofluid  2 nofluid
run_and_check nofluidg 1 nofluid
run_and_check nofluidg 3 nofluid
run_and_check melt     1 melt
run_and_check hydro    2 hydro

if [[ $overall -ne 0 ]]; then
  echo FAIL
  exit 1
fi
echo PASS
