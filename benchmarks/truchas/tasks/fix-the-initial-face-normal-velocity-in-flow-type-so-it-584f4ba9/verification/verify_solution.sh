#!/bin/bash
# Hidden verifier: initial face-normal velocity of the flow solver.
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

[[ -f "$SRC/src/truchas/flow/flow_type.F90" || -d "$SRC/src/truchas" ]] || fail "not a Truchas tree: $SRC"

# ---------------------------------------------------------------------------
# 1. Copy the tree and apply environment-compatibility shims (modern HDF5,
#    HYPRE, Exodus, gfortran, no SWIG/Python dev).  These touch only build
#    plumbing and unrelated modules; each is skipped if its anchor is absent.
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
( cd "$SRC" && tar --exclude=./.git -cf - . ) | ( cd "$TREE" && tar -xf - )

python3 - "$TREE" <<'EOF'
import re, sys, os
os.chdir(sys.argv[1])
def rd(p): return open(p).read()
def wr(p,s): open(p,'w').write(s)
def sub(p, old, new, count=-1):
    if not os.path.exists(p): return
    s = rd(p)
    if old in s: wr(p, s.replace(old, new, count))
def rsub(p, pat, rep, count=0):
    if not os.path.exists(p): return
    wr(p, re.sub(pat, rep, rd(p), count=count, flags=re.M | re.S))
sub('CMakeLists.txt','find_package(PythonLibs REQUIRED)','')
sub('CMakeLists.txt','find_package(NumPy)','')
sub('CMakeLists.txt','''if(NOT SWIG_FOUND)
  message(FATAL_ERROR "Could NOT find a suitable swig executable")
endif()''','')
sub('CMakeLists.txt','add_subdirectory(test)','')
sub('src/CMakeLists.txt','add_subdirectory(python)','')
sub('src/CMakeLists.txt','add_subdirectory(tools)','')
sub('src/packages/danu/CMakeLists.txt','set(ENABLE_Python  ON)','set(ENABLE_Python  OFF)')
sub('cmake/Modules/FindExodus.cmake','search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)','set(EXODUS_VERSION 825)')
d='src/packages/danu/src/'
rsub(d+'danu_link.h', r'^herr_t (danu_link_create_(hard|external|soft))', r'hid_t \1')
rsub(d+'danu_mesh.h', r'^herr_t mesh_create_coordinates', 'hid_t mesh_create_coordinates')
rsub(d+'danu_mesh.h', r'^hid_t  mesh_create_connectivity', 'herr_t mesh_create_connectivity')
rsub(d+'danu_dataset.h', r'^herr_t (danu_data_read_(int|strings|strings2))\(', r'hid_t \1(')
t='src/truchas/'
p=t+'flow/algebraic_turb_model_type.F90'
rsub(p, r"call params%get\('cmu', this%cmu, 0\.05_r8\)", "call params%get('cmu', this%cmu, default=0.05_r8)")
rsub(p, r"call params%get\('ke fraction', this%ke_fraction, 0\.1_r8\)", "call params%get('ke fraction', this%ke_fraction, default=0.1_r8)")
p=t+'distributed_mesh/mesh_manager.F90'
if os.path.exists(p):
    s=rd(p)
    if "any_mesh(smesh)" in s or "any_mesh(umesh)" in s or "any_mesh())" in s:
        s=s.replace("call plist%set ('mesh', any_mesh(smesh))","am%mesh => smesh; call plist%set ('mesh', am)")
        s=s.replace("call plist%set ('mesh', any_mesh(umesh))","am%mesh => umesh; call plist%set ('mesh', am)")
        s=s.replace("call plist%set ('mesh', any_mesh())","call plist%set ('mesh', am0)")
        s=s.replace("    logical :: enabled, em_mesh\n","    logical :: enabled, em_mesh\n    type(any_mesh) :: am\n",1)
        s=re.sub(r"(subroutine read_truchas_mesh_namelists \(lun\).*?type\(parameter_list\), pointer :: plist\n)", r"\1    type(any_mesh) :: am0\n", s, count=1, flags=re.S)
        wr(p,s)
p=t+'flow/turbulence_models.F90'
if os.path.exists(p) and "call pp%get('type', model, stat=stat)" in rd(p):
    sub(p,"call pp%get('type', model, stat=stat)","call pp%get('type', model, stat=stat, errmsg=errmsg_)")
    rsub(p, r"^(\s*character\(:\), allocatable :: model)[ \t]*$", r"\1, errmsg_", count=1)
p=t+'flow/flow_bc_factory_type.F90'
if os.path.exists(p) and "call plist%get(param, const, stat=stat)" in rd(p):
    sub(p,"call plist%get(param, const, stat=stat)","call plist%get(param, const, stat=stat, errmsg=errmsg_)")
    rsub(p, r"^(\s*character\(:\), allocatable :: name)[ \t]*$", r"\1, errmsg_")
p=t+'solver/hypre_ext.c'
if os.path.exists(p) and 'HYPRE_Initialized' not in rd(p):
    sub(p,"  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD","  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD")
    sub(p,"  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD","  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD")
EOF

mkdir -p "$TREE/config"
cat > "$TREE/config/linux-gcc.cmake" <<'EOF'
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE ON CACHE BOOL "")
set(HDF5_C_COMPILER_EXECUTABLE /nonexistent CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
EOF

# ---------------------------------------------------------------------------
# 2. Configure and build the truchas executable.
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
for tgt in pgslib_fe ubiksolve danu_f truchas_exe; do
  /opt/truchas-tools/build-truchas.sh --target "$tgt" > "$SCRATCH/build-$tgt.log" 2>&1 \
    || { grep -E -A8 "FAILED|Error" "$SCRATCH/build-$tgt.log" | head -60 >&2; fail "build of $tgt failed"; }
done
EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"
echo "verify: built $EXE"

# ---------------------------------------------------------------------------
# 3. Meshes (embedded copies of test/diverging-duct/mesh2*.gen).
# ---------------------------------------------------------------------------
MESHDIR="$SCRATCH/meshes"; mkdir -p "$MESHDIR"
base64 -d > "$MESHDIR/mesh2.gen.gz" <<'B64'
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
B64
base64 -d > "$MESHDIR/mesh2-roty.gen.gz" <<'B64'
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
Ntl3ne+vyT7rfF9N9lXn+2myjzrfRZM906qLUX2L6nmOrHl9jepkVO+i+p58N0z2MKveR3U7qr9R
HY3qYVT/ozoe1ePku1qyp1j1OaqzUb2MvhfV+aheR3U3qp/Jd6dkj6/qaVQ/pDog1fOoLkf1Naon
Ul1Qvsske25V06taXtXwqiZN9WTyNsifoJ8z3y2SPbDyBaimTfVm8oeqTl+1/Kp5u7S2966P7ElV
PZp8nLoLQ35N1cypPk33Xsibme/eyB5R3VkhX6Vq7lS/pjso5JPUPRSqyct3YWTPpmr2VN+meuVb
a34nhGr6VO8m72K+myJ7KHWng3yHurtBNYGqh5OPUPc0yEuY74rId0SoBlU1hapdUw2aaslUE6ba
LtW05bsb8p0NqnVTzZpqz1RDplow1cCplk01afkuhXyHgmrVVHOm2jHVzKn2TTVsqkVTTVm+2yDf
aaBaM9XYqVZONW+qXVMNmmrvJtTKdwxk/1v2uWU/W/atZa9/9nJlT1b22GcPVfZCZW979i5lD1L2
lDdWY7Aag9UY/L+PwQ78X/ObjIXZ+Jazd3Ol///mVVb+bZ7HvMkz8JC/7h4W+16f4rudTv4u+JA1
RlbhWX4HX0ozPMbj+LwLfGyar1jjabV7T8yX1hGv0uH8DlP4XEfgE9bYextP8Ha8Ki3ct2K/3SS+
g87uAbZxusb9vuZr64qXqRu/90S+r07u+bUxvRbP7w58vvvj8R3L77nY5xp5fG38r8PjuxPPb0v3
1tpzNZ7foSM+Xs0V6/H8vo9PthUe3Sd5fhp9TjNfruaVDe6FNX/aSXilTub51XO31OdB89lqDtqI
p3YXPtXW7lW1Z17P6zKfO80Xq/lqEx7a3fhO2+B5fZzn/C2fb4s8t23GW1rDJ9oWj+tjjI/lPkeb
b1Xz4Bb8oAW+z3bu/bTxqHG1wud185nq/9mK/7MBH2d7PKSPMh4HsC6cw7owkPlyEPPlYObLfKdH
Nx9H5jPt7mNJ3k7zKQ/ysWQe00d8DJpf9KgmHswhPkbNx3k03kr8keYFH+Zrifkds99yMr7JY5t4
ES/xOcD8jMfhMcQnqDnCfIg98P1l3+EE9+ppbdrjybvC5xh56LRemdcOv5x556/0Ncz8b/jvzHM/
yte1Pd600T6HyUumtc48Z/jGNMfJA6b1z3xg+NA0B8pPpjXRfGNj+Fvxz7BuHVTbe5fJUNa5gjXr
OnTAt1kPLmB+v5D5ehhr2Wi0wm2sAX9gfbsW/fAL1oeHWPOuQVPcytrxe9bBUeiMMawrD7I2Xo32
uIU15wHWy6vQIzezHt3PGjoSjXITa9V9tb13xR3A2ncHa9JlrKOtWRdvZ736AWtsG9bM37KWDWf9
bct6+hvWuRGsze1Ya3/NGpjvQWnPOvwr1sfL0RYN6Iz+6I6+/wF5TN90UIAAAA==
B64
gunzip "$MESHDIR/mesh2.gen.gz" "$MESHDIR/mesh2-roty.gen.gz"

# ---------------------------------------------------------------------------
# 4. Input deck generator: inviscid sector-of-annulus flow, uniform initial
#    velocity VEL, short run.
# ---------------------------------------------------------------------------
make_deck() { # dir mesh "vx, vy, vz"  "inlet bc vector"
  local dir=$1 mesh=$2 vel=$3 bcv=$4
  mkdir -p "$dir"
  cp "$MESHDIR/$mesh" "$dir/"
  cat > "$dir/run.inp" <<EOF
&MESH mesh_file = '$mesh'/
&OUTPUTS
  output_t = 0.0, 0.05
  output_dt = 0.05
/
&SIMULATION_CONTROL
  phase_start_times = 0.05
  phase_init_dt_factor = 1.0
/
&PHYSICS
  flow = .true.
/
&FLOW
  inviscid = .true.
  courant_number = 0.5
/
&FLOW_CORRECTOR
  rel_tol = 1.0e-6
  abs_tol = 0.0
  max_ds_iter = 10
  max_amg_iter = 25
  krylov_method = 'cg'
/
&NUMERICS
  dt_init = 1.0e-2
  dt_grow = 1.05
  dt_min  = 1.0e-6
  dt_max  = 1.0
/
&FLOW_BC
  name = 'inflow'
  face_set_ids = 1
  condition = 'velocity dirichlet'
  data_constant = $bcv
/
&FLOW_BC
  name = 'inflow-p'
  face_set_ids = 1
  condition = 'pressure neumann'
/
&FLOW_BC
  name = 'outflow'
  face_set_ids = 2
  condition = 'pressure dirichlet'
  data_constant = 2.0
/
&FLOW_BC
  name = 'wall'
  face_set_ids = 3
  condition = 'slip'
/
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = $vel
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
  property_name(1) = 'density',       property_constant(1) = 4.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
/
&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
EOF
}

run_case() { # dir nproc
  local dir=$1 np=$2
  ( cd "$dir" && mpirun --allow-run-as-root --oversubscribe -np "$np" "$EXE" run.inp > run.log 2>&1 ) \
    || { tail -30 "$dir/run.log" >&2; fail "truchas run failed in $(basename "$dir") (np=$np)"; }
  [[ -f "$dir/run_output/run.h5" ]] || fail "no HDF5 output in $(basename "$dir")"
}

check_case() { # dir "vx vy vz"
  python3 - "$1/run_output/run.h5" "$2" <<'EOF'
import sys, h5py, numpy as np
fn, vel = sys.argv[1], np.array([float(x) for x in sys.argv[2].split()])
f = h5py.File(fn, 'r')
X = f['Meshes/DEFAULT/Nodal Coordinates'][:]
C = f['Meshes/DEFAULT/Element Connectivity'][:] - 1
series = f['Simulations/MAIN/Series Data']
names = sorted(series.keys(), key=lambda s: int(s.split()[-1]))
s1 = series[names[0]]
fv = s1['Face_Vel'][:]
vc = s1['Z_VC'][:]
umag = np.linalg.norm(vel)
# sanity: initial cell velocity is the prescribed uniform field
if np.max(np.abs(vc - vel)) > 1e-10 * umag:
    print("initial cell velocity not uniform/as specified: max dev %g" % np.max(np.abs(vc - vel)))
    sys.exit(1)
# hex sides (degenerate-hex legacy ordering), outward oriented
sides = [(0,1,5,4),(1,2,6,5),(2,3,7,6),(0,4,7,3),(0,3,2,1),(4,5,6,7)]
exp = np.zeros_like(fv)
for c in range(C.shape[0]):
    for k, sd in enumerate(sides):
        p = X[C[c, list(sd)]]
        a = 0.5 * np.cross(p[2] - p[0], p[3] - p[1])
        exp[c, k] = a.dot(vel) / np.linalg.norm(a)
# invariant to side ordering within each cell
err = np.max(np.abs(np.sort(exp, axis=1) - np.sort(fv, axis=1)))
print("initial face-normal velocity: max abs error = %.3e (|u| = %.3g)" % (err, umag))
if err > 1e-8 * umag:
    sys.exit(1)
# sanity on the last output: face velocities must remain O(|u|) (guards
# against rescaling only the output rather than the solver state)
s2 = series[names[-1]]
fv2 = s2['Face_Vel'][:]
m2 = np.max(np.abs(fv2))
print("final output: max |face velocity| = %.3g" % m2)
if not (0.3 * umag <= m2 <= 3.0 * umag) or not np.all(np.isfinite(fv2)):
    print("final face velocities out of physical range")
    sys.exit(1)
sys.exit(0)
EOF
}

declare -a CASES=(
  "c1|mesh2.gen|1.0, 0.0, 0.0|1.0, 0.0, 0.0|1.0 0.0 0.0|1"
  "c2|mesh2.gen|1.5, -0.5, 0.0|1.5, -0.5, 0.0|1.5 -0.5 0.0|1"
  "c3|mesh2-roty.gen|0.707106781186547, 0.0, 0.707106781186547|0.707106781186547, 0.0, 0.707106781186547|0.707106781186547 0.0 0.707106781186547|1"
  "c4|mesh2-roty.gen|0.707106781186547, 0.0, 0.707106781186547|0.707106781186547, 0.0, 0.707106781186547|0.707106781186547 0.0 0.707106781186547|2"
)
for spec in "${CASES[@]}"; do
  IFS='|' read -r name mesh vel bcv velsp np <<< "$spec"
  dir="$SCRATCH/runs/$name"
  make_deck "$dir" "$mesh" "$vel" "$bcv"
  run_case "$dir" "$np"
  echo "verify: case $name ($mesh, u=[$velsp], np=$np)"
  check_case "$dir" "$velsp" || fail "case $name: initial face velocities incorrect"
done

echo PASS
