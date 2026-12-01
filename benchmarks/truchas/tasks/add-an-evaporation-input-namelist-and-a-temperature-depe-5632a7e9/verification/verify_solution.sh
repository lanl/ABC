#!/bin/bash
# Hidden verifier: EVAPORATION boundary condition for Truchas heat transport.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
if [ ! -f "$SRC/CMakeLists.txt" ] && [ -f "$SRC/truchas/CMakeLists.txt" ]; then SRC="$SRC/truchas"; fi
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 OMPI_MCA_rmaps_base_oversubscribe=1
export OMPI_MCA_btl_vader_single_copy_mechanism=none

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

# ---------------------------------------------------------------------------
# 1. Build (copy of the tree + toolchain-compat shims; source logic untouched)
# ---------------------------------------------------------------------------
cat > "$SCRATCH/compat_build.sh" <<'CBEOF'
# Usage: compat_build.sh <truchas-source-tree> <work-dir>
# Copies the source tree into <work-dir>/src, applies toolchain-compatibility
# shims (gfortran 11 / HDF5 1.14 / no SWIG), configures and builds truchas_exe.
# Prints the path of the built executable on the last line of stdout.
set -euo pipefail
SRC_IN="$1"; WORK="$2"
mkdir -p "$WORK"
CSRC="$WORK/src"; CBLD="$WORK/build"; FAKE="$WORK/fake"
mkdir -p "$CSRC" "$CBLD" "$FAKE/bin" "$FAKE/inc" "$FAKE/exo" "$FAKE/swig"
rsync -a --delete --exclude .git --exclude 'build/' --exclude 'install/' "$SRC_IN"/ "$CSRC"/

# --- fake tools/headers only needed to satisfy configure-time checks
printf '#!/bin/sh\necho ""\necho "SWIG Version 2.0.12"\n' > "$FAKE/bin/swig"; chmod +x "$FAKE/bin/swig"
touch "$FAKE/inc/Python.h" "$FAKE/swig/swig.swg"
for f in /opt/truchas-tpl/include/*; do ln -sf "$f" "$FAKE/exo/"; done
rm -f "$FAKE/exo/exodusII.h"
sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' /opt/truchas-tpl/include/exodusII.h > "$FAKE/exo/exodusII.h"
printf '#!/bin/sh\nexec /usr/bin/ninja -w dupbuild=warn "$@"\n' > "$FAKE/bin/ninja"; chmod +x "$FAKE/bin/ninja"
PYLIB=$(ls /usr/lib/x86_64-linux-gnu/libpython3*.so* 2>/dev/null | head -1)
NPINC=$(python3 -c 'import numpy;print(numpy.get_include())' 2>/dev/null || echo /usr/include)

# --- source shims (no-ops if already applied)
D="$CSRC/src/packages/danu/src"
if [ -d "$D" ]; then
  sed -i -E 's/^hid_t( +)danu_link_create_(soft|hard|external)\(/herr_t\1danu_link_create_\2(/' "$D/link.c" || true
  sed -i -E 's/^hid_t mesh_create_coordinates\(/herr_t mesh_create_coordinates(/; s/^herr_t mesh_create_connectivity\(/hid_t mesh_create_connectivity(/' "$D/mesh.c" || true
  sed -i -E 's/^( ?)hid_t danu_data_read_int\(/\1herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings(2?)\(/herr_t danu_data_read_strings\1(/' "$D/dataset.c" || true
fi
MM="$CSRC/src/truchas/distributed_mesh/mesh_manager.F90"
if [ -f "$MM" ]; then
python3 - "$MM" <<'PY'
import sys,re
p=sys.argv[1]; s=open(p).read(); o=s
s=s.replace("    type(simpl_mesh), pointer :: smesh\n\n","    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: mbox__\n\n",1)
s=s.replace("call plist%set ('mesh', any_mesh(smesh))","mbox__%mesh => smesh\n          call plist%set ('mesh', mbox__)")
s=s.replace("call plist%set ('mesh', any_mesh(umesh))","mbox__%mesh => umesh\n          call plist%set ('mesh', mbox__)")
if "any_mesh())" in s:
    s=re.sub(r"(subroutine read_truchas_mesh_namelists \(lun\)(?:.|\n)*?type\(parameter_list\), pointer :: plist\n)", r"\1    type(any_mesh) :: ebox__\n", s, count=1)
    s=s.replace("call plist%set ('mesh', any_mesh())","call plist%set ('mesh', ebox__)")
if s!=o: open(p,'w').write(s)
PY
fi
mkdir -p "$CSRC/config"
cat > "$CSRC/config/linux-gcc.cmake" <<CFG
set(CMAKE_BUILD_TYPE Release CACHE STRING "")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "")
set(CMAKE_MAKE_PROGRAM "$FAKE/bin/ninja" CACHE FILEPATH "")
set(CMAKE_POLICY_VERSION_MINIMUM 3.5 CACHE STRING "")
set(PYTHON_LIBRARY "$PYLIB" CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR "$FAKE/inc" CACHE PATH "")
set(NUMPY_INCLUDE_DIRS "$NPINC" CACHE PATH "")
set(NUMPY_VERSION "1.0" CACHE STRING "")
set(SWIG_EXECUTABLE "$FAKE/bin/swig" CACHE FILEPATH "")
set(SWIG_DIR "$FAKE/swig" CACHE PATH "")
set(HDF5_C_COMPILER_EXECUTABLE "/nonexistent" CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE "/opt/truchas-tpl/lib/libtruchas-hdf5.so" CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE "/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so" CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR "/opt/truchas-tpl/include" CACHE PATH "")
set(HDF5_C_HL_INCLUDE_DIR "/opt/truchas-tpl/include" CACHE PATH "")
set(EXODUS_INCLUDE_DIR "$FAKE/exo" CACHE PATH "")
set(EXODUS_LIBRARY "/opt/truchas-tpl/lib/libexodus.so" CACHE FILEPATH "")
CFG

export TRUCHAS_SOURCE_DIR="$CSRC" TRUCHAS_BUILD_DIR="$CBLD" TRUCHAS_INSTALL_DIR="$WORK/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; echo "configure failed (log: $WORK/configure.log)" >&2; exit 1; }
{ /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$WORK/build0.log" 2>&1 || true; /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1 || /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1; } || { grep -A15 '^FAILED' "$WORK/build.log" | head -80 >&2; echo "build failed (log: $WORK/build.log)" >&2; exit 1; }
EXE=$(ls "$CBLD"/src/truchas/t-* 2>/dev/null | head -1)
[ -x "$EXE" ] || { echo "truchas executable not found" >&2; exit 1; }
echo "$EXE"
CBEOF
chmod +x "$SCRATCH/compat_build.sh"
sed -i "s|--exclude 'build/' --exclude 'install/'|--exclude '/build/' --exclude '/install/'|" "$SCRATCH/compat_build.sh"
echo "== building Truchas from $SRC"
EXE=$("$SCRATCH/compat_build.sh" "$SRC" "$SCRATCH/work" | tail -1) || fail "build failed"
[ -x "$EXE" ] || fail "no executable"
echo "executable: $EXE"

# ---------------------------------------------------------------------------
# 2. Test decks
# ---------------------------------------------------------------------------
CASES="$SCRATCH/cases"; mkdir -p "$CASES"
base64 -d > "$CASES/cube.g.gz" <<'MESHEOF'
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
AAA=
MESHEOF
gunzip "$CASES/cube.g.gz"

# Deck generator: $1 = output file, $2 = extra BC/EVAPORATION text, $3 = t_end, $4 = flux on face set 2
make_deck() {
  local out="$1" extra="$2" tend="${3:-400.0}" f2="${4:-0.0}"
  cat > "$out" <<DECK
&MESH
  mesh_file = 'cube.g'
/
&OUTPUTS
  output_t = 0.0, ${tend}
  output_dt = ${tend}
/
&PHYSICS
  heat_transport = .true.
  fluid_flow = .false.
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-5
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-5
  nlk_tol            = 0.01
  nlk_preconditioner = 'ssor'
  verbose_stepping   = .true.
/
&NUMERICS
  dt_init = 1.0d-4
  dt_min  = 1.0d-9
  dt_grow = 5.0
  dt_max  = 100.0
/
&DS_BOUNDARY_CONDITION
  name = 'hot wall'
  variable = 'temperature'
  condition = 'dirichlet'
  face_set_ids = 1
  data_constant = 1000.0
/
&DS_BOUNDARY_CONDITION
  name = 'evaporating wall'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 2
  data_constant = ${f2}
/
&DS_BOUNDARY_CONDITION
  name = 'insulated walls'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 3, 4, 5, 6
  data_constant = 0.0
/
${extra}
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  temperature = 1000.0
/
&MATERIAL
  material_number = 1
  material_name = 'stuff'
  density = 1.0
  material_feature = 'background'
/
&PHASE
  name = 'stuff'
  property_name(1) = 'density',       property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
/
&MATERIAL_SYSTEM
  name = 'stuff'
  phases = 'stuff'
/
DECK
}

# run_case name deck-extra [np] [tend] [f2]; leaves $CASES/name/{run.log,rc}
run_case() {
  local name="$1" extra="$2" np="${3:-1}" tend="${4:-400.0}" f2="${5:-0.0}"
  local d="$CASES/$name"; mkdir -p "$d"; cp "$CASES/cube.g" "$d/"
  make_deck "$d/$name.inp" "$extra" "$tend" "$f2"
  local rc
  if [ "$np" = 1 ]; then
    ( cd "$d" && timeout 300 "$EXE" "$name.inp" > run.log 2>&1 ); rc=$?
  else
    ( cd "$d" && timeout 300 mpirun --oversubscribe -np "$np" "$EXE" "$name.inp" > run.log 2>&1 ); rc=$?
  fi
  echo "$rc" > "$d/rc"
  echo "  case $name: exit=$rc"
}

normal_end() { grep -q "terminated normally" "$CASES/$1/run.log" && [ "$(cat "$CASES/$1/rc")" = 0 ]; }

EVAP_B="&EVAPORATION
  prefactor = 1.0e9
  activation_energy = 41572.3
  face_set_ids = 2
/"
EVAP_C="&EVAPORATION
  prefactor = 5.0
  temp_exponent = 1.5
  activation_energy = 41572.3
  face_set_ids = 2
/"

echo "== running cases"
run_case base ""
run_case evapB "$EVAP_B"
run_case evapC "$EVAP_C" 1 400.0 50.0
run_case evapBp "$EVAP_B" 2

for c in base evapB evapC evapBp; do
  normal_end $c || { tail -30 "$CASES/$c/run.log"; fail "case $c did not terminate normally"; }
done

# ---------------------------------------------------------------------------
# 3. Physics checks against the analytic 1-D steady state
# ---------------------------------------------------------------------------
cat > "$SCRATCH/check.py" <<'PYEOF'
import sys, math, re, glob
import h5py, numpy as np
case_dir, a, beta, Ea, q0 = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
name = case_dir.rstrip('/').split('/')[-1]
f = h5py.File(f"{case_dir}/{name}_output/{name}.h5", 'r')
ser = f['Simulations/MAIN/Series Data']
last = max(ser.keys(), key=lambda k: int(k.split()[1]))
T = ser[last]['Z_TEMP'][:]
x = ser[last]['CENTROID'][:, 0]
t = float(ser[last].attrs['time'])
if a == 0.0:
    Tc = 1000.0 - q0
else:
    R = 8.3144598
    g = lambda m: (1000.0 - m) - q0 - a * m**beta * math.exp(-Ea/(R*m))
    lo, hi = 1.0, 1000.0
    for _ in range(300):
        m = 0.5*(lo+hi)
        if g(m) > 0: lo = m
        else: hi = m
    Tc = 0.5*(lo+hi)
Tref = 1000.0 + (Tc - 1000.0) * x
err = float(np.max(np.abs(T - Tref)))
print(f"  {name}: t={t:.1f} Tc(analytic)={Tc:.4f} Tcell range=[{T.min():.4f},{T.max():.4f}] max|T-Tref|={err:.3e}")
sys.exit(0 if err < 0.1 else 1)
PYEOF

echo "== physics checks"
python3 "$SCRATCH/check.py" "$CASES/base"   0.0 0.0 0.0 0.0     || fail "baseline (no EVAPORATION) steady state wrong"
python3 "$SCRATCH/check.py" "$CASES/evapB"  1.0e9 0.0 41572.3 0.0 || fail "evaporation case B (beta default 0) steady state wrong"
python3 "$SCRATCH/check.py" "$CASES/evapC"  5.0 1.5 41572.3 50.0  || fail "evaporation case C (beta=1.5 + superposed flux) steady state wrong"
python3 "$SCRATCH/check.py" "$CASES/evapBp" 1.0e9 0.0 41572.3 0.0 || fail "evaporation case B on 2 MPI ranks steady state wrong"

# ---------------------------------------------------------------------------
# 4. Nonlinear-solver efficiency (exact derivative in preconditioner and in
#    consistent-initial-state face solve). Reference implementation: 861 fn evals.
# ---------------------------------------------------------------------------
NFUN=$(grep -o 'NFUN:NPC=[0-9]*' "$CASES/evapB/evapB_output/evapB.log" | tail -1 | sed 's/.*=//; s/^0*//')
NFUN=${NFUN:-999999}
echo "  evapB cumulative residual evaluations: $NFUN (limit 1000)"
[ "$NFUN" -le 1000 ] || fail "nonlinear solver too inefficient: Jacobian/preconditioner contribution of the evaporation flux missing or wrong"

# ---------------------------------------------------------------------------
# 5. Input validation: each must terminate abnormally
# ---------------------------------------------------------------------------
echo "== input validation"
declare -A BAD
BAD[nopre]="&EVAPORATION
  activation_energy = 41572.3
  face_set_ids = 2
/"
BAD[negpre]="&EVAPORATION
  prefactor = -1.0
  activation_energy = 41572.3
  face_set_ids = 2
/"
BAD[zeropre]="&EVAPORATION
  prefactor = 0.0
  activation_energy = 41572.3
  face_set_ids = 2
/"
BAD[noea]="&EVAPORATION
  prefactor = 1.0e5
  face_set_ids = 2
/"
BAD[negea]="&EVAPORATION
  prefactor = 1.0e5
  activation_energy = -5.0
  face_set_ids = 2
/"
BAD[zeroea]="&EVAPORATION
  prefactor = 1.0e5
  activation_energy = 0.0
  face_set_ids = 2
/"
BAD[nofs]="&EVAPORATION
  prefactor = 1.0e5
  activation_energy = 41572.3
/"
BAD[dirfs]="&EVAPORATION
  prefactor = 1.0e5
  activation_energy = 41572.3
  face_set_ids = 1
/"
BAD[mixfs]="&EVAPORATION
  prefactor = 1.0e5
  activation_energy = 41572.3
  face_set_ids = 2, 1
/"
for k in nopre negpre zeropre noea negea zeroea nofs dirfs mixfs; do
  run_case "bad_$k" "${BAD[$k]}" 1 1.0
  if normal_end "bad_$k"; then fail "invalid EVAPORATION input ($k) was accepted"; fi
  [ "$(cat "$CASES/bad_$k/rc")" != 0 ] || fail "invalid input ($k) exited with status 0"
  grep -q "terminated normally" "$CASES/bad_$k/run.log" && fail "invalid input ($k) terminated normally"
  [ "$(cat "$CASES/bad_$k/rc")" = 124 ] && fail "invalid input ($k) hung"
done

echo "All checks passed."
echo PASS
