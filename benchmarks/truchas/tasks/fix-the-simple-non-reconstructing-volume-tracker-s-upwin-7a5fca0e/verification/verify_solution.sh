#!/bin/bash
# Hidden verifier: simple (non-reconstructing) volume tracker donor-cell update.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -d "$SRC/src/truchas" && -d "$SRC/truchas/src/truchas" ]]; then
  SRC="$SRC/truchas"
fi
[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "not a Truchas tree: $SRC"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

# --- copy the tree so we never mutate the graded workspace
mkdir -p "$SCRATCH/src"
tar -C "$SRC" --exclude=./.git -cf - . | tar -C "$SCRATCH/src" -xf - || fail "copy failed"

# --- toolchain compatibility shims for this (2019) snapshot with the image's
#     TPLs and gfortran-11.  All edits are idempotent no-ops if not applicable.
python3 - "$SCRATCH/src" <<'PYEOF' || fail "compat shim failed"
import os, sys, re
root = sys.argv[1]
def edit(rel, pairs):
    p = os.path.join(root, rel)
    if not os.path.exists(p): return
    s = open(p).read(); o = s
    for a, b in pairs:
        if a in s and b not in s: s = s.replace(a, b)
    if s != o: open(p, 'w').write(s)

base = ''
gp = os.path.join(root, 'config', 'gcc-opt.cmake')
if os.path.exists(gp): base = open(gp).read()
else: base = 'set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "")\n'
os.makedirs(os.path.join(root, 'config'), exist_ok=True)
open(os.path.join(root, 'config', 'linux-gcc.cmake'), 'w').write(base + '''
set(HDF5_DIR /opt/truchas-tpl/cmake CACHE PATH "")
set(HDF5_C_COMPILER_EXECUTABLE HDF5_C_COMPILER_EXECUTABLE-NOTFOUND CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')

edit('cmake/Modules/FindExodus.cmake', [(
 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)\n',
 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)\n'
 '  if(NOT EXODUS_VERSION MATCHES "^[0-9]+$")\n    set(EXODUS_VERSION 825)\n  endif()\n')])

edit('src/truchas/distributed_mesh/mesh_manager.F90', [
 ("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: vbox\n"),
 ("call plist%set ('mesh', any_mesh(smesh))", "vbox%mesh => smesh\n          call plist%set ('mesh', vbox)"),
 ("call plist%set ('mesh', any_mesh(umesh))", "vbox%mesh => umesh\n          call plist%set ('mesh', vbox)"),
])
edit('src/truchas/utilities/integer_set_type.F90', [
 ("    procedure, private :: set_add_array\n", "    procedure :: set_add_array\n")])
edit('src/truchas/materials/matl_mesh_func_type.F90', [
 ("call first%mset%add(matids)", "call first%mset%set_add_array(matids)"),
 ("call set%add(this%reg(n)%mlist)", "call set%set_add_array(this%reg(n)%mlist)")])
edit('src/truchas/flow/algebraic_turb_model_type.F90', [
 ("call params%get('cmu', this%cmu, 0.05_r8)", "call params%get('cmu', this%cmu, default=0.05_r8)"),
 ("call params%get('ke fraction', this%ke_fraction, 0.1_r8)", "call params%get('ke fraction', this%ke_fraction, default=0.1_r8)")])
PYEOF

# Configure needs a 'scipy' importable (only used by the python test harness).
mkdir -p "$SCRATCH/pyshim"
if ! python3 -c 'import scipy' >/dev/null 2>&1; then
  mkdir -p "$SCRATCH/pyshim/scipy"
  echo "__version__ = '1.0.0'" > "$SCRATCH/pyshim/scipy/__init__.py"
fi
export PYTHONPATH="$SCRATCH/pyshim${PYTHONPATH:+:$PYTHONPATH}"

export TRUCHAS_SOURCE_DIR="$SCRATCH/src"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }

built=0
for attempt in 1 2 3 4; do
  if /opt/truchas-tools/build-truchas.sh -- -k 0 > "$SCRATCH/build$attempt.log" 2>&1; then
    built=1; break
  fi
done
if [[ $built -ne 1 ]]; then
  grep -E "Error|FAILED" "$SCRATCH/build4.log" | head -30 >&2
  fail "build failed"
fi

EXE=""
for c in "$SCRATCH"/build/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && EXE=$c
done
[[ -n $EXE ]] || fail "truchas executable not found"

ADV="$SCRATCH/src/test/advection"
for m in mesh1a.gen mesh1a-rotz.gen; do
  [[ -f $ADV/$m ]] || fail "missing test mesh $m"
done

# --- write a two-fluid prescribed-flow advection deck
mkdeck() { # name mesh velocity body-geometry scale
  local name=$1 mesh=$2 vel=$3 body=$4 scale=$5
  mkdir -p "$SCRATCH/run/$name"
  cp "$ADV/$mesh" "$SCRATCH/run/$name/"
  cat > "$SCRATCH/run/$name/$name.inp" <<EOF
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  mesh_file = '$mesh'
  coordinate_scale_factor = $scale
/
&PHYSICS
  prescribed_flow = .true.
/
&ADVECTION_VELOCITY
  velocity_constant = $vel
/
&FLOW
  track_interfaces = .false.
  courant_number = 0.5
/
&NUMERICS
  dt_constant = 0.0625
/
&BODY
$body
  material_number = 2
  temperature = 0.0
/
&INTERFACES
  vof_method = 'divide'
  vof_tolerance = 1.0e-2
/
&BODY
  surface_name = 'background'
  material_number = 1
  temperature = 0.0
/
&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0
  material_feature = 'background'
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
  property_name(1) = 'density', property_constant(1) = 2.0
/
&MATERIAL_SYSTEM
  name = 'oil'
  phases = 'oil'
/
EOF
}

S=0.70710678118654752
mkdeck xpos   mesh1a.gen      "6.0, 0.0, 0.0"  "  surface_name = 'plane'
  axis = 'x'
  translation_pt = -6.0, 0.0, 0.0" 1.0
mkdeck xneg   mesh1a.gen      "-1.5, 0.0, 0.0" "  surface_name = 'plane'
  axis = 'x'
  translation_pt = 2.0, 0.0, 0.0" 0.5
mkdeck rotz   mesh1a-rotz.gen "8.48528137423857, 8.48528137423857, 0.0" "  surface_name = 'plane'
  axis = 'x'
  rotation_angle = 0, 0, 45
  translation_pt = -8.48528137423857, -8.48528137423857, 0.0" 2.0

run() { # name nprocs
  local name=$1 np=$2
  ( cd "$SCRATCH/run/$name" && timeout 600 mpirun -np "$np" "$EXE" "$name.inp" > run.log 2>&1 ) \
    || { tail -30 "$SCRATCH/run/$name/run.log" >&2; fail "truchas run $name (np=$np) failed"; }
  [[ -f "$SCRATCH/run/$name/${name}_output/$name.h5" ]] || fail "no output for $name"
}

run xpos 1
run xneg 3
run rotz 4

# --- compare against an independent first-order donor-cell reference
python3 - "$SCRATCH/run" <<'PYEOF' || fail "vof check failed"
import sys, os, h5py, numpy as np
root = sys.argv[1]
S = 1/np.sqrt(2)
cases = [  # name, unit direction of travel axis, signed speed along it, cell size
  ('xpos', np.array([1.0, 0.0, 0.0]),  6.0, 1.0),
  ('xneg', np.array([1.0, 0.0, 0.0]), -1.5, 0.5),
  ('rotz', np.array([S,   S,   0.0]), 12.0, 2.0),
]
ok = True
for name, ax, u, h in cases:
    f = h5py.File(os.path.join(root, name, name + '_output', name + '.h5'), 'r')
    sd = f['Simulations/MAIN/Series Data']
    ser = sorted(sd.keys(), key=lambda k: sd[k].attrs['sequence number'])
    g0, g1 = sd[ser[0]], sd[ser[-1]]
    nstep = int(g1.attrs['cycle']); t = float(g1.attrs['time'])
    dt = 0.0625
    if nstep != 32 or abs(t - 2.0) > 1e-10:
        print(name, 'unexpected cycle/time', nstep, t); ok = False; continue
    xc = (g0['CENTROID'][:] @ ax) / h
    col = np.rint(xc + 15.0).astype(int)
    if col.min() != 0 or col.max() != 30:
        print(name, 'unexpected geometry'); ok = False; continue
    v0 = g0['VOF'][:]
    nm = v0.shape[1]
    # initial column profile (uniform across each column)
    prof = np.array([[v0[col == i, m].mean() for m in range(nm)] for i in range(31)])
    c = abs(u) * dt / h   # Courant number
    p = prof[::-1].copy() if u < 0 else prof.copy()
    for n in range(nstep):
        up = np.vstack([p[:1], p[:-1]])   # inflow boundary: donor is the cell itself
        p = p - c * (p - up)
    ref = p[::-1] if u < 0 else p
    v1 = g1['VOF'][:]
    err = np.abs(v1 - ref[col]).max()
    tot0 = v0.sum(axis=0); tot1 = v1.sum(axis=0)
    rtot = ref[col].sum(axis=0)
    print(f'{name}: max|vof-ref|={err:.3e} vof range=[{v1.min():.3e},{v1.max():.3e}] '
          f'max|sum-1|={np.abs(v1.sum(1)-1).max():.3e} totals {tot0} -> {tot1} (ref {rtot})')
    if not np.isfinite(v1).all(): ok = False
    if err > 1e-8: ok = False
    if v1.min() < -1e-10 or v1.max() > 1 + 1e-10: ok = False
    if np.abs(v1.sum(1) - 1).max() > 1e-10: ok = False
    # interface must have actually moved (guards against a no-op update)
    if np.abs(v1 - v0).max() < 0.1: ok = False
sys.exit(0 if ok else 1)
PYEOF

echo PASS
