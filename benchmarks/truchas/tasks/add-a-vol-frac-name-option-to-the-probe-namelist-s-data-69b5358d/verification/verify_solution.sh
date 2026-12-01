#!/bin/bash
# Hidden verifier: PROBE data = 'vol-frac-<name>'
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[ -f "$SRC/CMakeLists.txt" ] || { [ -f "$SRC/truchas/CMakeLists.txt" ] && SRC="$SRC/truchas"; }
[ -f "$SRC/CMakeLists.txt" ] || fail "no Truchas source tree at $SRC"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

# ---- Chaco (missing from the prebuilt TPL stack): build a private copy ----
CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
mkdir -p "$SCRATCH/chaco/lib" "$SCRATCH/chaco/obj"
if [ -d "$CHACO_SRC" ]; then
  ( cd "$CHACO_SRC" && find . -name '*.c' ! -path ./main/main.c -print0 | \
      xargs -0 -P "$(getconf _NPROCESSORS_ONLN)" -I{} sh -c \
      'o=$(printf "%s" "{}" | tr "/." "__"); gcc-11 -O2 -fPIC -w -Imain -Iutil -c "{}" -o "$0/$o.o"' "$SCRATCH/chaco/obj" ) \
    || fail "could not compile chaco"
  gcc-11 -shared -o "$SCRATCH/chaco/lib/libchaco.so" "$SCRATCH"/chaco/obj/*.o -lm || fail "could not link chaco"
  export CHACO_ROOT="$SCRATCH/chaco"
fi

# ---- Private copy of the tree with petaca API compatibility edits ----
mkdir -p "$SCRATCH/src"
( cd "$SRC" && tar --exclude=./.git -cf - . ) | ( cd "$SCRATCH/src" && tar -xf - ) || fail "copy failed"
T="$SCRATCH/src"
grep -rlE '\b(params|plist)%name\(\)' "$T/src" --include='*.F90' | xargs -r sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g'
grep -rlE '%set_name\(' "$T/src" --include='*.F90' | xargs -r sed -i -E 's/%set_name\(/%set_path(/g'
f="$T/src/truchas/flow/algebraic_turb_model_type.F90"
[ -f "$f" ] && sed -i -E "s/(call params%get\('(cmu|ke fraction)', *this%[a-z_]+), *([0-9.]+_r8)\)/\1, default=\3)/" "$f"

export TRUCHAS_SOURCE_DIR="$T"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -B4 -A6 'Error' "$SCRATCH/build.log" | head -80; fail "build failed"; }

EXE=$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1)
[ -x "$EXE" ] || fail "truchas executable not found"

# ---- Test deck ----
RUN="$SCRATCH/run"; mkdir -p "$RUN"
cat > "$RUN/base.inp" <<'DECK'
&MESH
 x_axis%coarse_grid = 0.0, 1.0
 x_axis%intervals = 10
 y_axis%coarse_grid = -0.05, 0.05
 y_axis%intervals = 1
 z_axis%coarse_grid = -0.05, 0.05
 z_axis%intervals = 1
/

&OUTPUTS
  output_t = 0.0, 0.2
  output_dt = 0.2
/

&PHYSICS
  materials = 'stuff', 'other', 'VOID'
  heat_transport = .true.
/

&MATERIAL
  name = 'stuff'
  phases = 'solid', 'liquid'
  density = 4.0
  conductivity = 1.0
  specific_heat = 0.5
/

&PHASE
  name = 'solid'
/

&PHASE
  name = 'liquid'
/

&PHASE_CHANGE
  low_temp_phase = 'solid'
  high_temp_phase = 'liquid'
  solidus_temp = 9.0
  liquidus_temp = 10.0
  latent_heat = 1.0
/

&MATERIAL
  name = 'other'
  density = 2.0
  conductivity = 1.0
  specific_heat = 1.0
/

&BODY
  surface_name = 'box'
  translation_pt = 0.25, 0.0, 0.0
  length = 0.47, 1.0, 1.0
  material_name = 'liquid'
  temperature = 9.6
/

&BODY
  surface_name = 'box'
  translation_pt = 0.7, 0.0, 0.0
  length = 0.3, 1.0, 1.0
  material_name = 'other'
  temperature = 9.6
/

&BODY
  surface_name = 'background'
  material_name = 'VOID'
  temperature = 9.6
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 1.0e-3
  nlk_preconditioner = 'ssor'
/

&NUMERICS
  dt_init = 1.0d-3
  dt_min  = 1.0d-7
  dt_grow = 1.2
  dt_max  = 0.02
/

&THERMAL_BC
  name = 'left cold'
  type = 'temperature'
  face_set_ids = 1
  temp = 5.0
/

&THERMAL_BC
  name = 'adiabatic'
  type = 'flux'
  face_set_ids = 2, 3, 4, 5, 6
  flux = 0.0
/
DECK

PROBES="stuff:solid:liquid:other:VOID"
cp "$RUN/base.inp" "$RUN/vf.inp"
for c in A:0.43 B:0.87 C:0.13; do
  tag=${c%%:*}; x=${c#*:}
  for n in stuff solid liquid other VOID; do
    cat >> "$RUN/vf.inp" <<P
&PROBE
  data_file = '${tag}_${n}.dat'
  coord = ${x}, 0.01, -0.01
  data = 'vol-frac-${n}'
  digits = 12
/
P
  done
done

( cd "$RUN" && timeout 600 mpiexec -n 1 "$EXE" -o:out vf.inp > run.log 2>&1 )
rc=$?
if [ $rc -ne 0 ]; then
  grep -iE 'fatal|error|not available' "$RUN/run.log" | head -10
  fail "truchas run with vol-frac probes failed (rc=$rc)"
fi

python3 - "$RUN/out" <<'PY' || fail "probe values incorrect"
import sys, os, glob
import numpy as np, h5py
out = sys.argv[1]
h5s = glob.glob(os.path.join(out, '*.h5'))
assert len(h5s) == 1, "expected one h5 file"
f = h5py.File(h5s[0], 'r')
cm = f['Simulations/MAIN/Non-series Data/CELLMAP'][:] - 1
inv = np.empty(cm.size, int); inv[cm] = np.arange(cm.size)
conn = f['Meshes/DEFAULT/Element Connectivity'][:]
xyz = f['Meshes/DEFAULT/Nodal Coordinates'][:]
nm = f['Simulations/MAIN/Non-series Data/NODEMAP'][:]
# centroids of h5-ordered cells (connectivity is 1-based into h5 node order)
cent = np.array([xyz[row-1].mean(axis=0) for row in conn])
ser = f['Simulations/MAIN/Series Data']
series = []
for k in ser:
    t = float(np.ravel(ser[k].attrs['time'])[0])
    series.append((t, ser[k]['VOF'][:]))
series.sort()
assert len(series) >= 2
# phase columns: solid, liquid, other, VOID
cols = {'solid':[0], 'liquid':[1], 'stuff':[0,1], 'other':[2], 'VOID':[3]}
nbad = 0
def load(fn):
    d = np.loadtxt(fn, comments='#', ndmin=2)
    return d
for tag, x in (('A',0.43),('B',0.87),('C',0.13)):
    p = np.array([x, 0.01, -0.01])
    cell = int(np.argmin(((cent - p)**2).sum(axis=1)))
    data = {}
    for n in cols:
        fn = os.path.join(out, f'{tag}_{n}.dat')
        if not os.path.exists(fn):
            print('missing probe file', fn); nbad += 1; continue
        d = load(fn)
        if d.shape[1] != 2:
            print(fn, 'expected 2 columns (time, value), got', d.shape[1]); nbad += 1; continue
        data[n] = d
        for t, vof in series:
            i = np.where(np.abs(d[:,0] - t) <= 1e-9*max(1.0, abs(t)))[0]
            if i.size == 0:
                print(fn, 'no probe row at output time', t); nbad += 1; continue
            got = d[i[-1],1]
            exp = vof[cell, cols[n]].sum()
            if abs(got - exp) > 1e-9:
                print(f'{fn}: t={t} got {got} expected {exp}'); nbad += 1
    if all(n in data for n in ('stuff','solid','liquid')):
        s, a, b = data['stuff'], data['solid'], data['liquid']
        if s.shape != a.shape or s.shape != b.shape:
            print(tag, 'probe row counts differ'); nbad += 1
        else:
            err = np.abs(s[:,1] - (a[:,1] + b[:,1])).max()
            if err > 1e-9:
                print(tag, 'material probe != sum of phase probes, max err', err); nbad += 1
            if tag == 'A':
                mid = (a[:,1] > 0.05) & (a[:,1] < 0.8)
                if not mid.any():
                    print('expected intermediate solid fraction history at A'); nbad += 1
    if all(n in data for n in cols):
        tot = data['stuff'][:,1] + data['other'][:,1] + data['VOID'][:,1]
        if np.abs(tot - 1).max() > 1e-9:
            print(tag, 'stuff+other+VOID != 1'); nbad += 1
print('probe check failures:', nbad)
sys.exit(1 if nbad else 0)
PY

# ---- Negative case: unknown name must be rejected ----
cp "$RUN/base.inp" "$RUN/bad.inp"
cat >> "$RUN/bad.inp" <<'P'
&PROBE
  data_file = 'bad.dat'
  coord = 0.43, 0.0, 0.0
  data = 'vol-frac-nosuchthing'
/
P
( cd "$RUN" && timeout 600 mpiexec -n 1 "$EXE" -o:outbad bad.inp > bad.log 2>&1 )
rc=$?
[ $rc -ne 0 ] || fail "unknown vol-frac name was accepted"
grep -q 'not available' "$RUN/bad.log" "$RUN"/outbad/*.log 2>/dev/null || fail "unknown name not rejected with 'not available' error"

echo PASS
exit 0
