#!/bin/bash
# Hidden verifier: FLOW_BC inflow_material support.
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/src/truchas/flow/flow_bc_namelist.F90" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/src/truchas/flow/flow_bc_namelist.F90" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source under $WS"; echo FAIL; exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

# ---------------------------------------------------------------------------
# 1. Copy the tree to scratch and apply toolchain-compatibility shims (these
#    only adapt the 2019 build to the modern TPL/compiler stack; none touch
#    flow or volume-tracking code).
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude .git --exclude '/build*/' "$SRC/" "$TREE/"

cat > "$SCRATCH/compat.py" <<'PYEOF'
#!/usr/bin/env python3
"""Apply toolchain-compatibility shims to a scratch copy of a 2019-era Truchas
tree so it builds against the modern TPL stack (HDF5 1.14, HYPRE 2.31, modern
Petaca, gfortran 11, Python 3) shipped in this container.  None of these shims
touch flow / volume-tracking physics code."""
import os, re, sys

root = sys.argv[1]

def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    with open(p) as f:
        s = f.read()
    t = fn(s)
    if t != s:
        with open(p, 'w') as f:
            f.write(t)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
with open(cfg, 'w') as f:
    f.write('''set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -w" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -w -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')

def top(s):
    s = s.replace('find_package(PythonLibs REQUIRED)', '#find_package(PythonLibs REQUIRED)')
    s = re.sub(r'^find_package\(NumPy\)', '#find_package(NumPy)', s, flags=re.M)
    s = re.sub(r'find_package\(Exodus "[0-9]+"\)', 'find_package(Exodus)', s)
    s = re.sub(r'# SWIG program\nfind_package\(SWIG\).*?endif\(\)\nif\(NOT SWIG_FOUND\)\n.*?endif\(\)\n', '', s, flags=re.S)
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\(python\)', '#add_subdirectory(python)', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))

def rettype(pairs):
    def fn(s):
        for name, t in pairs:
            s = re.sub(r'^(\s*)(hid_t|herr_t)(\s+)' + re.escape(name) + r'\(',
                       lambda m: m.group(1) + t + m.group(3) + name + '(', s, flags=re.M)
        return s
    return fn
d = 'src/packages/danu/src/'
edit(d + 'dataset.c', rettype([('danu_data_read_int', 'herr_t'), ('danu_data_read_strings', 'herr_t'),
                               ('danu_data_read_strings2', 'herr_t')]))
edit(d + 'link.c', rettype([('danu_link_create_soft', 'herr_t'), ('danu_link_create_hard', 'herr_t'),
                            ('danu_link_create_external', 'herr_t')]))
edit(d + 'mesh.c', rettype([('mesh_create_coordinates', 'herr_t'), ('mesh_create_connectivity', 'hid_t')]))

edit('src/truchas/utilities/integer_set_type.F90',
     lambda s: re.sub(r'^(\s*)elemental subroutine set_add \(', r'\1subroutine set_add (', s, flags=re.M))

edit('src/truchas/flow/algebraic_turb_model_type.F90',
     lambda s: s.replace("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)")
                .replace("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)"))

def mm(s):
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))",
                  "block; type(any_mesh) :: am_tmp; am_tmp%mesh => smesh; call plist%set ('mesh', am_tmp); end block")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))",
                  "block; type(any_mesh) :: am_tmp; am_tmp%mesh => umesh; call plist%set ('mesh', am_tmp); end block")
    s = s.replace("call plist%set ('mesh', any_mesh())",
                  "block; type(any_mesh) :: am_tmp; call plist%set ('mesh', am_tmp); end block")
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)

edit('src/truchas/flow/turbulence_models.F90',
     lambda s: s.replace("call pp%get('type', model, stat=stat)",
                         "if (pp%is_parameter('type')) then\n      call pp%get('type', model)\n"
                         "      stat = 0\n    else\n      stat = 1\n    end if"))

def hyp(s):
    if 'abcrunner_hypre_init' in s:
        return s
    return s + '\n#include "HYPRE_utilities.h"\nstatic void __attribute__((constructor)) abcrunner_hypre_init(void) { HYPRE_Init(); }\n'
edit('src/truchas/solver/hypre_ext.c', hyp)
PYEOF
python3 "$SCRATCH/compat.py" "$TREE" || fail "compat shims"

export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log"; fail "configure"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build1.log" 2>&1 \
  || { grep -E "FAILED|Error" -A5 "$SCRATCH/build1.log" | head -40; fail "build pgslib"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build2.log" 2>&1 \
  || { grep -E "FAILED|Error" -A8 "$SCRATCH/build2.log" | head -60; fail "build truchas"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && EXE="$c"
done
[[ -n $EXE ]] || fail "truchas executable not found"
echo "executable: $EXE"

MESH="$TREE/test/free-surf-flow/mesh2.g"
[[ -f $MESH ]] || fail "mesh2.g missing"

# ---------------------------------------------------------------------------
# 2. Input decks
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run"; mkdir -p "$RUN"; cp "$MESH" "$RUN/mesh2.g"

common_head() {  # $1 = final time, $2 = output dt, $3 = extra water MATERIAL line
cat <<DECK
&MESH
  mesh_file = 'mesh2.g'
/
&OUTPUTS
  output_t  = 0.0, $1
  output_dt = $2
/
&SIMULATION_CONTROL
  phase_start_times = $1
  phase_init_dt_factor = 1.0
/
&PHYSICS
  flow = .true.
/
&NUMERICS
  dt_init = 0.001
  dt_grow = 1.05
  dt_min  = 1.0e-05
  dt_max  = 1.0
/
&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
  nested_dissection = f
/
&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/
&INTERFACES
 vof_method = 'divide'
 vof_tolerance = 1.0e-3
/
&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0
  $3
/
&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
/
&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
&MATERIAL
  material_name = 'oil'
  material_number = 2
  density = 1.0
/
&PHASE
  name = 'oil'
  property_name(1) = 'density', property_constant(1) = 1.0
/
&MATERIAL_SYSTEM
  name = 'oil'
  phases = 'oil'
/
&FLOW_BC
  name = 'symmetry'
  condition = 'slip'
  face_set_ids = 3
/
DECK
}

# Deck A: pipe initially void except a water slug at the left; velocity inlet
# on the left (side set 1) injecting OIL (material 2); pressure outlet right.
velocity_deck() {  # $1 = extra inlet line
common_head 4.0 2.0 ""
cat <<DECK
&FLOW_BC
  name = 'inlet'
  condition = 'velocity'
  face_set_ids = 1
  data_constant = 1.0, 0.0, 0.0
  $1
/
&FLOW_BC
  name = 'outlet'
  condition = 'pressure'
  face_set_ids = 2
  data_constant = 0.0
/
&BODY
  surface_name = 'plane'
  axis = 'x'
  translation_pt = -2.0, 0.0, 0.0
  material_number = 3
  velocity = 1.0, 0.0, 0.0
  temperature = 0.0
/
&BODY
  surface_name = 'background'
  mesh_material_number = 1
  material_number = 1
  velocity = 1.0, 0.0, 0.0
  temperature = 0.0
/
&MATERIAL
  material_name = 'void'
  material_number = 3
  density = 0.0
  material_feature = 'background'
/
DECK
}

# Deck B: pipe full of water; inflow through a PRESSURE boundary on the left
# (side set 1) tagged with oil; prescribed outflow velocity on the right.
pressure_deck() {
common_head 2.0 1.0 "material_feature = 'background'"
cat <<DECK
&FLOW_BC
  name = 'left'
  condition = 'pressure'
  face_set_ids = 1
  data_constant = 0.0
  inflow_material = 2
/
&FLOW_BC
  name = 'right'
  condition = 'velocity'
  face_set_ids = 2
  data_constant = 1.0, 0.0, 0.0
/
&BODY
  surface_name = 'background'
  mesh_material_number = 1
  material_number = 1
  velocity = 1.0, 0.0, 0.0
  temperature = 0.0
/
DECK
}

velocity_deck "inflow_material = 2" > "$RUN/vin.inp"
velocity_deck ""                    > "$RUN/vdef.inp"
pressure_deck                       > "$RUN/pin.inp"

run_case() {  # $1 = name, $2 = nprocs
  ( cd "$RUN" && timeout 600 mpirun --allow-run-as-root --oversubscribe -np "$2" "$EXE" "$1.inp" \
      > "$RUN/$1.stdout" 2>&1 ) || { tail -30 "$RUN/$1.stdout"; fail "truchas run $1 (np=$2) failed"; }
  [[ -f "$RUN/$1_output/$1.h5" ]] || fail "no output for $1"
}

echo "== run velocity-inlet case (np=1)";   run_case vin 1
echo "== run default case (np=1)";          run_case vdef 1
echo "== run pressure-inlet case (np=2)";   run_case pin 2

# ---------------------------------------------------------------------------
# 3. Physics checks on the VOF field (columns are materials 1,2,3 in order)
# ---------------------------------------------------------------------------
python3 - "$RUN" <<'PYEOF' || fail "physics checks"
import sys, h5py, numpy as np
run = sys.argv[1]
ok = True
def check(cond, msg):
    global ok
    print(("ok   " if cond else "FAIL ") + msg)
    ok &= bool(cond)

def load(name):
    f = h5py.File(f"{run}/{name}_output/{name}.h5", "r")
    sd = f["Simulations/MAIN/Series Data"]
    keys = sorted(sd.keys(), key=lambda k: sd[k].attrs["time"])
    first, last = sd[keys[0]], sd[keys[-1]]
    cc = first["CENTROID"][:]
    return cc, first["VOF"][:], last["VOF"][:], float(last.attrs["time"])

# cell volume of mesh2: 0.2 x 0.2 x 0.2 ; inlet area 0.2*1.0 = 0.2
CV = 0.008

# --- A: velocity inlet with inflow_material = 2 (oil) ---
cc, v0, v1, t = load("vin")
check(abs(t - 4.0) < 1e-8, f"vin final time {t}")
check(v1.shape[1] == 3, "vin has 3 material VOF columns")
water0, water1 = v0[:,0].sum()*CV, v1[:,0].sum()*CV
oil1 = v1[:,1].sum()*CV
print(f"vin: water {water0:.5f} -> {water1:.5f}, oil {oil1:.5f} (expect 0.8)")
check(abs(water1 - water0) <= 1e-3*water0, "vin: water volume conserved (no water injected)")
check(abs(oil1 - 0.8) <= 0.008, "vin: injected oil volume = u*A*t = 0.8")
x = cc[:,0]
behind = x < 1.3
check(behind.sum() > 0 and v1[behind,1].min() > 0.99, "vin: cells x<1.3 are filled with oil")
slug = (x > 1.5) & (x < 1.9)
check(v1[slug,0].min() > 0.99, "vin: water slug advected to 1.6<=x<=1.8")
check(v1[x > 2.15, 2].min() > 0.99, "vin: void ahead of slug")

# --- default behaviour (no inflow_material): proportional to donor cell ---
cc, v0, v1, t = load("vdef")
water1 = v1[:,0].sum()*CV; oil1 = v1[:,1].sum()*CV
print(f"vdef: water {water1:.5f} (expect 0.9), oil {oil1:.6f} (expect 0)")
check(abs(water1 - 0.9) <= 0.009, "vdef: inlet keeps fluxing water (donor-cell proportional)")
check(oil1 < 1e-6, "vdef: no oil appears without inflow_material")

# --- B: pressure inlet with inflow_material = 2, run on 2 ranks ---
cc, v0, v1, t = load("pin")
check(abs(t - 2.0) < 1e-8, f"pin final time {t}")
water1 = v1[:,0].sum()*CV; oil1 = v1[:,1].sum()*CV
print(f"pin: water {water1:.5f} (expect 0.6), oil {oil1:.5f} (expect 0.4)")
check(abs(oil1 - 0.4) <= 0.004, "pin: oil injected through pressure boundary = 0.4")
check(abs(water1 - 0.6) <= 0.004, "pin: water remaining = 0.6")
x = cc[:,0]
check(v1[x < -2.15, 1].min() > 0.99, "pin: cells next to inlet are oil")
check(v1[x > -0.15, 0].min() > 0.99, "pin: downstream cells still water")

sys.exit(0 if ok else 1)
PYEOF

echo PASS
