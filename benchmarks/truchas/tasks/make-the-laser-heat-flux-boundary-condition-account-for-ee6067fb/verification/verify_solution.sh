#!/bin/bash
# Hidden verifier: oriented-flux thermal BC + vector-valued DED head laser.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

ROOT="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f $ROOT/CMakeLists.txt && -d $ROOT/src/truchas ]]; then
  SRC=$ROOT
elif [[ -f $ROOT/truchas/CMakeLists.txt && -d $ROOT/truchas/src/truchas ]]; then
  SRC=$ROOT/truchas
else
  fail "cannot locate Truchas source tree under $ROOT"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# Build helper (copy of tree + TPL-compat shims + configure + build truchas_exe)
cat > "$SCRATCH/compat-build.sh" <<'HELPER'
#!/bin/bash
# usage: compat-build.sh SRC_TREE WORKDIR
# Copies SRC_TREE to WORKDIR/src, applies compatibility shims for the
# container's newer TPL stack, configures and builds the truchas executable
# in WORKDIR/build.  Prints the path of the executable on the last line.
set -euo pipefail
SRC_IN=$1
WD=$2
mkdir -p "$WD"
WD=$(cd "$WD" && pwd)
S=$WD/src
STUB=$WD/stubs
B=$WD/build
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
rm -rf "$S"
mkdir -p "$S"
tar -C "$SRC_IN" --exclude=.git -cf - . | tar -C "$S" -xf -

# ---- source compatibility shims (petaca/hypre API drift) ----
grep -rlZ --include=*.F90 -E '(params|plist)%name\(\)' "$S/src" | xargs -0 -r sed -i -E 's/(params|plist)%name\(\)/\1%path()/g'
f=$S/src/truchas/flow/algebraic_turb_model_type.F90
[[ -f $f ]] && sed -i -E "s/call params%get\('cmu', this%cmu, 0.05_r8\)/call params%get('cmu', this%cmu, default=0.05_r8)/; s/call params%get\('ke fraction', this%ke_fraction, 0.1_r8\)/call params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" "$f"
f=$S/src/truchas/materials/material_factory.F90
[[ -f $f ]] && sed -i -E "s/call params%get\(pname, flag, stat=stat\)$/call params%get(pname, flag, stat=stat, errmsg=errmsg)/" "$f"
for f in $S/src/truchas/functions/vector_func_factories.F90 $S/src/truchas/functions/scalar_func_factories.F90; do
  [[ -f $f ]] && sed -i -E "s/call plist%get\(param, fname, stat=stat\)$/call plist%get(param, fname, stat=stat, errmsg=errmsg)/" "$f"
done
f=$S/src/truchas/setup/vof/body_factories.F90
[[ -f $f ]] && sed -i -E "s/call params%get\('point-on-plane', x, stat=stat\)$/call params%get('point-on-plane', x, stat=stat, errmsg=errmsg)/" "$f"
f=$S/src/truchas/flow/turbulence_models.F90
if [[ -f $f ]] && ! grep -q compat_errmsg "$f"; then
  sed -i -E "s/call pp%get\('type', model, stat=stat\)$/call pp%get('type', model, stat=stat, errmsg=compat_errmsg)/; s/^(    logical ::off_)$/\1\n    character(:), allocatable :: compat_errmsg/" "$f"
fi
f=$S/src/truchas/solver/hypre_ext.c
if [[ -f $f ]] && ! grep -q HYPRE_Initialized "$f"; then
  sed -i 's/^  int ierr;$/  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();/' "$f"
fi

# ---- TPL discovery stubs ----
mkdir -p "$STUB/bin" "$STUB/lib" "$STUB/include"
ln -sf "$TPL/lib/libtruchas-hdf5.so" "$STUB/lib/libhdf5.so"
ln -sf "$TPL/lib/libtruchas-hdf5_hl.so" "$STUB/lib/libhdf5_hl.so"
cat > "$STUB/bin/h5pcc" <<EOS
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = "-showconfig" ]; then cat $TPL/lib/libhdf5.settings; exit \$?; fi
  if [ "\$a" = "-show" ]; then echo mpicc -I$TPL/include -L$STUB/lib -lhdf5_hl -lhdf5; exit 0; fi
done
exec mpicc "\$@" -I$TPL/include -L$STUB/lib -Wl,-rpath,$TPL/lib -lhdf5_hl -lhdf5
EOS
chmod +x "$STUB/bin/h5pcc"
for h in "$TPL"/include/*; do ln -sf "$h" "$STUB/include/"; done
rm -f "$STUB/include/exodusII.h"
sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$TPL/include/exodusII.h" > "$STUB/include/exodusII.h"
printf '#include <stdio.h>\n#include <stdlib.h>\nint interface(){fprintf(stderr,"chaco partitioner not available in this build; use 1 rank or partitioner=metis\\n");abort();return 1;}\n' > "$STUB/chaco.c"
gcc -shared -fPIC "$STUB/chaco.c" -o "$STUB/lib/libchaco.so"

export TRUCHAS_SOURCE_DIR=$S TRUCHAS_BUILD_DIR=$B TRUCHAS_INSTALL_DIR=$WD/install
/opt/truchas-tools/configure-truchas.sh Release > "$WD/configure1.log" 2>&1 || true
cmake -D HDF5_C_COMPILER_EXECUTABLE="$STUB/bin/h5pcc" \
      -D EXODUS_INCLUDE_DIR="$STUB/include" -D EXODUS_LIBRARY="$TPL/lib/libexodus.so" \
      -D CHACO_LIBRARY="$STUB/lib/libchaco.so" "$B" > "$WD/configure2.log" 2>&1 || { tail -n 30 "$WD/configure2.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WD/build.log" 2>&1 || { grep -E -A5 'Error|FAILED' "$WD/build.log" | head -n 80 >&2; exit 1; }
exe=$(ls "$B"/src/truchas/t-* 2>/dev/null | head -n 1)
[[ -x $exe ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
HELPER
chmod +x "$SCRATCH/compat-build.sh"

echo "=== building Truchas from $SRC"
EXE=$("$SCRATCH/compat-build.sh" "$SRC" "$SCRATCH/work" | tail -n 1) || fail "build failed"
[[ -x $EXE ]] || fail "no truchas executable"
echo "executable: $EXE"

RUN="$SCRATCH/runs"
mkdir -p "$RUN"
cd "$RUN"

# ---------------------------------------------------------------------------
# Input decks
common_tail() {
cat <<'EOD'
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 1.0
/
EOD
}

# Slab [0,1]x[0,.25]x[0,.25] rotated 60 deg about z; Dirichlet T=1 on the
# x-min end (set 1); oriented flux on the x-max end (set 2); insulated sides.
slab_deck() {  # $1 = oriented-flux BC body lines, $2 = extra namelists, $3 = mode (htsd|fht)
  local mats="materials = 'stuff'" ds="" flow="" fluid="" out_t="0.0, 500.0" out_dt="500.0" dtmax="100.0" dtinit="1.0d-5"
  if [[ $3 == fht ]]; then
    mats="materials = 'stuff', 'VOID'
  flow = .true."
    ds="  stepping_method = 'Non-adaptive BDF1'
  residual_atol = 1.0e-10
  residual_rtol = 1.0e-6
  max_nlk_itr = 20"
    flow="&FLOW
  inviscid = .true.
  courant_number = 0.4
/
&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 10
  krylov_method = 'cg'
/"
    fluid="  is_fluid = T"
    out_t="0.0, 50.0"; out_dt="50.0"; dtmax="2.0"; dtinit="1.0d-3"
  fi
cat <<EOD
&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 8
  y_axis%coarse_grid = 0.0, 0.25
  y_axis%intervals   = 2
  z_axis%coarse_grid = 0.0, 0.25
  z_axis%intervals   = 2
  rotation_angles = 0.0, 0.0, 60.0
/
&OUTPUTS
  output_t = $out_t
  output_dt = $out_dt
/
&PHYSICS
  $mats
  heat_transport = .true.
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-5
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-5
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
$ds
/
&NUMERICS
  dt_init = $dtinit
  dt_min  = 1.0d-7
  dt_grow = 10.0
  dt_max  = $dtmax
/
&THERMAL_BC
  name = 'cold end'
  type = 'temperature'
  face_set_ids = 1
  temp = 1.0
/
&THERMAL_BC
  name = 'heated end'
  type = 'oriented-flux'
  face_set_ids = 2
$1
/
&THERMAL_BC
  name = 'insulated sides'
  type = 'flux'
  face_set_ids = 3, 4, 5, 6
  flux = 0.0
/
$2
$flow
&MATERIAL
  name = 'stuff'
$fluid
  density = 4.0
  specific_heat = 0.5
  conductivity = 2.0
/
EOD
common_tail
}

QA="  vflux = -3.0, 1.0, 5.0"
slab_deck "$QA" "" htsd > htsd_const.inp
slab_deck "$QA" "" fht > fht_const.inp
slab_deck "  vflux_func = 'qvec'" "&VFUNCTION
  name = 'qvec'
  type = 'tabular'
  tabular_data(:,1) = 0.0,    -3.0, 1.0, 5.0
  tabular_data(:,2) = 1.0e4,  -3.0, 1.0, 5.0
/" htsd > htsd_func.inp
# second constant vector, different direction (also exercises upper case keyword)
slab_deck "  VFLUX = 2.0, -4.0, 7.0" "" htsd > htsd_const2.inp

# error decks
slab_deck "  vflux = -3.0, 1.0, 5.0
  vflux_func = 'qvec'" "&VFUNCTION
  name = 'qvec'
  type = 'tabular'
  tabular_data(:,1) = 0.0,    -3.0, 1.0, 5.0
  tabular_data(:,2) = 1.0e4,  -3.0, 1.0, 5.0
/" htsd > err_both.inp
slab_deck "  vflux = -3.0, 1.0" "" htsd > err_partial.inp
slab_deck "" "" htsd > err_none.inp

# DED laser on a column [0,.25]^2 x [0,1] rotated 40 deg about x; laser on the
# z-max face (set 6), cold z-min face (set 5).
cat > laser.inp <<'EOD'
&MESH
  x_axis%coarse_grid = 0.0, 0.25
  x_axis%intervals   = 2
  y_axis%coarse_grid = 0.0, 0.25
  y_axis%intervals   = 2
  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals   = 8
  rotation_angles = 40.0, 0.0, 0.0
/
&OUTPUTS
  output_t = 0.0, 500.0
  output_dt = 500.0
/
&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/
&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-5
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-5
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/
&NUMERICS
  dt_init = 1.0d-5
  dt_min  = 1.0d-7
  dt_grow = 10.0
  dt_max  = 100.0
/
&TOOLPATH
  name = 'fixed'
  start_coord = 0.125, -0.5, 0.75
  command_string = '[["setflag",0],["dwell",1.0e5]]'
/
&DED_HEAD
  toolpath = 'fixed'
  laser_type = 'gaussian'
  laser_power = 62831.85307179586
  laser_sigma = 100.0
  laser_absorp = 0.8
  laser_time_const = 0.0
/
&VFUNCTION
  name = 'laser'
  type = 'DED-HEAD-LASER'
/
&THERMAL_BC
  name = 'cold end'
  type = 'temperature'
  face_set_ids = 5
  temp = 1.0
/
&THERMAL_BC
  name = 'lasered end'
  type = 'oriented-flux'
  face_set_ids = 6
  vflux_func = 'laser'
/
&THERMAL_BC
  name = 'insulated sides'
  type = 'flux'
  face_set_ids = 1, 2, 3, 4
  flux = 0.0
/
&MATERIAL
  name = 'stuff'
  density = 4.0
  specific_heat = 0.5
  conductivity = 2.0
/
EOD
common_tail >> laser.inp

# ---------------------------------------------------------------------------
cat > check.py <<'EOD'
import sys, glob, h5py, numpy as np
outdir, axis, ang, qs, k, tmin = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4], float(sys.argv[5]), float(sys.argv[6])
files = glob.glob(outdir + '/*.h5')
if len(files) != 1:
    print('no unique h5 output'); sys.exit(1)
f = h5py.File(files[0], 'r')
x = f['Meshes/DEFAULT/Nodal Coordinates'][:]
cn = f['Meshes/DEFAULT/Element Connectivity'][:]
ss = f['Simulations/MAIN/Series Data']
s = sorted(ss.keys(), key=lambda k: int(k.split()[-1]))[-1]
t = float(np.ravel(ss[s].attrs['time'])[0])
if t < tmin:
    print('final output time %g < %g' % (t, tmin)); sys.exit(1)
T = ss[s + '/Z_TEMP'][:]
c = np.array([x[cc - 1].mean(axis=0) for cc in cn])
a = np.radians(ang)
if axis == 'z':     # slab along x rotated about z
    n = np.array([np.cos(a), np.sin(a), 0.0])
else:               # column along z rotated about x
    n = np.array([0.0, -np.sin(a), np.cos(a)])
q = np.array([float(v) for v in qs.split(',')])
Tref = 1.0 - (q @ n) / k * (c @ n)
err = np.max(np.abs(T - Tref))
print('t=%g  q.n=%.6f  max|T-Tref|=%.3e  Tmax=%.6f' % (t, q @ n, err, T.max()))
sys.exit(0 if err < 1e-5 else 1)
EOD

run() {  # $1 = deck basename
  rm -rf "out_$1"
  "$EXE" -o:"out_$1" "$1.inp" > "$1.log" 2>&1 < /dev/null
}

status=0
check_ok() {  # name axis angle q tmin
  local name=$1
  if ! run "$name"; then
    echo "[$name] truchas run failed"; tail -n 5 "$name.log"; status=1; return
  fi
  if python3 check.py "out_$name" "$2" "$3" "$4" 2.0 "$5"; then
    echo "[$name] ok"
  else
    echo "[$name] temperature field does not match oriented-flux solution"; status=1
  fi
}

check_ok htsd_const  z 60 "-3,1,5" 499
check_ok htsd_const2 z 60 "2,-4,7"  499
check_ok htsd_func   z 60 "-3,1,5" 499
check_ok fht_const   z 60 "-3,1,5" 49
# laser: flux vector = (0,0,-0.8)
check_ok laser       x 40 "0,0,-0.8" 499

for e in err_both err_partial err_none; do
  if run "$e"; then
    echo "[$e] invalid input was accepted (expected a fatal input error)"; status=1
  elif grep -q "terminated normally" "$e.log"; then
    echo "[$e] invalid input was accepted"; status=1
  else
    echo "[$e] rejected as expected"
  fi
done

if [[ $status -ne 0 ]]; then
  echo FAIL
  exit 1
fi
echo PASS
exit 0
