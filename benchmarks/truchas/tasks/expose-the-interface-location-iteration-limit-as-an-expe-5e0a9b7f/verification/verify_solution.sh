#!/bin/bash
# Hidden verifier: FLOW/location_iter_max keyword + plane-locator non-convergence crash fix.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/src/truchas/flow/flow_namelist.F90" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/src/truchas/flow/flow_namelist.F90" ]]; then
  SRC="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

# ---------------------------------------------------------------------------
# 1. Private copy of the tree with TPL-compatibility shims (the image ships
#    newer third-party libraries than this 2021 source expects).
# ---------------------------------------------------------------------------
CSRC="$SCRATCH/src"
mkdir -p "$CSRC"
tar -C "$SRC" --exclude=.git -cf - . | tar -C "$CSRC" -xf - || fail "copy of source tree failed"

sed -i 's/find_package(Exodus "514")/find_package(Exodus)/' "$CSRC/CMakeLists.txt"
files=$(grep -rlE '\b(params|plist)%name\(\)' "$CSRC/src" 2>/dev/null || true)
[[ -n "$files" ]] && sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g' $files
atm="$CSRC/src/truchas/flow/algebraic_turb_model_type.F90"
[[ -f "$atm" ]] && sed -i -E \
  -e "s/params%get\('cmu', this%cmu, 0.05_r8\)/params%get('cmu', this%cmu, default=0.05_r8)/" \
  -e "s/params%get\('ke fraction', this%ke_fraction, 0.1_r8\)/params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" "$atm"

# Chaco stub (partitioner not needed for serial runs)
mkdir -p "$SCRATCH/stub"
echo 'int interface(void){return 1;}' > "$SCRATCH/stub/chaco.c"
gcc -shared -fPIC "$SCRATCH/stub/chaco.c" -o "$SCRATCH/stub/libchaco.so" || fail "chaco stub build failed"

# Petaca rebuilt without the GNU_PR93762 workaround (that ABI crashes this tree)
PETSRC="$SCRATCH/petaca-src"
if [[ -d /opt/build/truchas-tpl/petaca/src/petaca ]]; then
  cp -r /opt/build/truchas-tpl/petaca/src/petaca "$PETSRC"
else
  tb=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz 2>/dev/null | head -1)
  [[ -n "$tb" ]] || fail "petaca source not found"
  mkdir -p "$PETSRC" && tar -xzf "$tb" -C "$PETSRC" --strip-components=1
fi
sed -i 's/^\(.*\)\$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>/#&/' "$PETSRC/CMakeLists.txt"
cmake -S "$PETSRC" -B "$SCRATCH/petaca-build" -G Ninja \
  -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$TPL" \
  -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF > "$SCRATCH/petaca.log" 2>&1 \
  && cmake --build "$SCRATCH/petaca-build" --parallel > "$SCRATCH/petaca.log" 2>&1 \
  || { tail -30 "$SCRATCH/petaca.log" >&2; fail "petaca rebuild failed"; }
PETLIB=$(dirname "$(find "$SCRATCH/petaca-build" -name 'libpetaca.so' | head -1)")
[[ -n "$PETLIB" && -f "$PETLIB/libpetaca.so" ]] || fail "rebuilt libpetaca.so not found"

# ---------------------------------------------------------------------------
# 2. Configure + build the truchas executable
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$CSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
mkdir -p "$TRUCHAS_BUILD_DIR"
cat > "$TRUCHAS_BUILD_DIR/CMakeCache.txt" <<EOF
HDF5_C_COMPILER_EXECUTABLE:FILEPATH=HDF5_C_COMPILER_EXECUTABLE-NOTFOUND
HDF5_hdf5_LIBRARY_RELEASE:FILEPATH=$TPL/lib/libtruchas-hdf5.so
HDF5_hdf5_hl_LIBRARY_RELEASE:FILEPATH=$TPL/lib/libtruchas-hdf5_hl.so
HDF5_C_INCLUDE_DIR:PATH=$TPL/include
EXODUS_LIBRARY:FILEPATH=$TPL/lib/libexodus.so
CHACO_LIBRARY:FILEPATH=$SCRATCH/stub/libchaco.so
EOF

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log" >&2; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A6 -E 'Error|FAILED' "$SCRATCH/build.log" | head -60 >&2; fail "build failed"; }
EXE=$(find "$TRUCHAS_BUILD_DIR/src/truchas" -maxdepth 1 -name 't-*' -type f -perm -u+x | head -1)
[[ -n "$EXE" ]] || fail "truchas executable not found"

# ---------------------------------------------------------------------------
# 3. Input decks: 2-fluid advection of an oblique planar interface
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run"
mkdir -p "$RUN"
make_deck() {  # $1=name  $2=extra FLOW line
  cat > "$RUN/$1.inp" <<EOF
&OUTPUTS
  output_t  = 0.0, 2.0
  output_dt = 2.0
/
&MESH
  x_axis%coarse_grid = -15.5, 15.5
  x_axis%intervals   = 31
  y_axis%coarse_grid = -15.5, 15.5
  y_axis%intervals   = 31
  z_axis%coarse_grid = -0.5, 0.5
  z_axis%intervals   = 1
/
&PHYSICS
  materials = 'water', 'oil'
  prescribed_flow = .true.
/
&ADVECTION_VELOCITY
  velocity_constant = 6.0, 0.0, 0.0
/
&FLOW
  vol_track_subcycles = 4
  courant_number = 0.5
  $2
/
&NUMERICS
  dt_constant = 0.0625
/
&BODY
  surface_name = 'plane'
  axis = 'x'
  rotation_angle = 0, 0, 26.5650511770780
  translation_pt = -6.0, 0.0, 0.0
  material_name = 'oil'
  temperature = 0.0
/
&BODY
  surface_name = 'background'
  material_name = 'water'
  temperature = 0.0
/
&MATERIAL
  name = 'water'
  is_fluid = T
  density = 1.0
/
&MATERIAL
  name = 'oil'
  is_fluid = T
  density = 2.0
/
EOF
}

run_deck() {  # $1=name ; echoes exit code
  ( cd "$RUN" && LD_LIBRARY_PATH="$PETLIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
      timeout 600 "$EXE" -o:"out_$1" "$1.inp" > "$1.stdout" 2>&1 ); echo $?
}

make_deck def  ""
make_deck it1  "location_iter_max = 1"
make_deck it3  "location_iter_max = 3"
make_deck it40 "location_iter_max = 40"
make_deck it0  "location_iter_max = 0"
make_deck itm5 "location_iter_max = -5"

rc=$(run_deck def)
[[ "$rc" == 0 ]] || { tail -20 "$RUN/def.stdout" >&2; fail "default deck failed (rc=$rc)"; }

for n in it1 it3 it40; do
  rc=$(run_deck $n)
  if [[ "$rc" != 0 ]]; then
    tail -20 "$RUN/$n.stdout" >&2
    fail "deck $n (valid location_iter_max) did not complete normally (rc=$rc)"
  fi
  grep -q "terminated normally" "$RUN/$n.stdout" || fail "deck $n did not terminate normally"
done

for n in it0 itm5; do
  rc=$(run_deck $n)
  [[ "$rc" != 0 ]] || fail "deck $n (invalid location_iter_max) was accepted; expected a fatal input error"
  grep -q "terminated normally" "$RUN/$n.stdout" && fail "deck $n terminated normally"
  if grep -qi "cannot match namelist object" "$RUN/$n.stdout"; then
    fail "deck $n: location_iter_max is not a recognised FLOW namelist variable"
  fi
  # must abort during input processing, before any time stepping
  if grep -qE "^ *(STEP|CYCLE)[ :]|Cycle +[0-9]+" "$RUN/$n.stdout"; then
    fail "deck $n: run started time stepping despite invalid input"
  fi
done

# ---------------------------------------------------------------------------
# 4. Physics-visible checks on final VOF field
# ---------------------------------------------------------------------------
python3 - "$RUN" <<'PY' || fail "VOF comparison failed"
import sys, glob, h5py, numpy as np
run = sys.argv[1]
def final_vof(name):
    fs = glob.glob(f"{run}/out_{name}/*.h5")
    assert fs, f"no h5 output for {name}"
    with h5py.File(fs[0], "r") as f:
        s = f["Simulations/MAIN/Series Data"]
        k = sorted(s.keys(), key=lambda x: int(x.split()[-1]))[-1]
        t = float(s[k].attrs["time"])
        return np.array(s[k]["VOF"][:]), t
d, td = final_vof("def")
ok = True
for n in ("it1", "it3", "it40"):
    v, t = final_vof(n)
    if abs(t - 2.0) > 1e-9 or abs(td - 2.0) > 1e-9:
        print(f"{n}: final time {t} (expected 2.0)"); ok = False; continue
    if v.shape != d.shape:
        print(f"{n}: shape mismatch"); ok = False; continue
    if not np.all(np.isfinite(v)):
        print(f"{n}: non-finite VOF"); ok = False; continue
    diff = np.abs(v - d).max()
    print(f"{n}: max|VOF - VOF_default| = {diff:.3e}")
    if n == "it40":
        if diff > 1e-12:
            print("location_iter_max=40 must reproduce the default"); ok = False
    else:
        if diff < 1e-3:
            print(f"{n}: iteration limit has no effect on interface reconstruction"); ok = False
sys.exit(0 if ok else 1)
PY

echo PASS
exit 0
