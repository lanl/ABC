#!/bin/bash
# Hidden verifier: species mass-transfer-coefficient (MTC) boundary condition.
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1
NPROC=$(getconf _NPROCESSORS_ONLN)

########################################################################
# Compatibility TPL overlay (the image's TPL stack is newer than this
# Truchas vintage: HDF5 config version check, missing Chaco, Petaca API).
########################################################################
TPL=/opt/truchas-tpl
OV="$SCRATCH/tpl"
WK="$SCRATCH/tplwork"
mkdir -p "$OV/lib" "$OV/cmake" "$WK"
for d in "$TPL"/*; do
  b=$(basename "$d")
  case "$b" in lib|cmake) ;; *) ln -sfn "$d" "$OV/$b" ;; esac
done
for f in "$TPL"/lib/*; do ln -sfn "$f" "$OV/lib/$(basename "$f")"; done
for f in "$TPL"/cmake/*; do ln -sfn "$f" "$OV/cmake/$(basename "$f")"; done
rm -f "$OV/cmake/hdf5-config.cmake" "$OV/cmake/hdf5-config-version.cmake"
echo "include(\"$TPL/cmake/hdf5-config.cmake\")" > "$OV/cmake/hdf5-config.cmake"
cat > "$OV/cmake/hdf5-config-version.cmake" <<'EOV'
set(PACKAGE_VERSION "1.14.4")
if(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
else()
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
endif()
EOV

if [[ ! -e "$TPL/lib/libchaco.so" ]]; then
  C=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d "$C" ]] || fail "chaco sources not found"
  mkdir -p "$WK/chaco"
  find "$C" -name '*.c' ! -path '*/main/main.c' -print0 | \
    xargs -0 -P "$NPROC" -I{} sh -c 'gcc-11 -O2 -fPIC -w -I"$1/main" -I"$1/util" -c "$2" -o "$3/$(echo "$2" | md5sum | cut -c1-16).o"' _ "$C" {} "$WK/chaco" \
    || fail "chaco compile failed"
  rm -f "$OV/lib/libchaco.so"
  gcc-11 -shared -o "$OV/lib/libchaco.so" "$WK"/chaco/*.o -lm || fail "chaco link failed"
fi

PETTAR=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz 2>/dev/null | head -1)
[[ -n "$PETTAR" ]] || fail "petaca tarball not found"
mkdir -p "$WK/pet"
tar xzf "$PETTAR" -C "$WK/pet" || fail "petaca untar failed"
P=$(ls -d "$WK"/pet/petaca-* | head -1)
python3 - "$P" <<'EOP' || fail "petaca patch failed"
import sys
P = sys.argv[1]
c = open(P + '/CMakeLists.txt').read()
c = c.replace('$<$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>', '')
open(P + '/CMakeLists.txt', 'w').write(c)
p = P + '/src/parameter_list_type.F90'
s = open(p).read()
if 'procedure :: name => path' not in s:
    s = s.replace("    procedure :: path\n", "    procedure :: path\n    procedure :: name => path\n", 1)
if 'get_scalar_real64_compat' not in s:
    s = s.replace("""        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64
""", """        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64, &
        get_scalar_real64_compat
    procedure, private :: get_scalar_real64_compat
""", 1)
    s = s.replace("""  end subroutine get_scalar_real64
""", """  end subroutine get_scalar_real64

  recursive subroutine get_scalar_real64_compat(this, name, value, dflt)
    class(parameter_list), intent(inout) :: this
    character(*), intent(in) :: name
    real(real64), intent(out) :: value
    real(real64), intent(in) :: dflt
    call this%get_scalar_real64(name, value, default=dflt)
  end subroutine get_scalar_real64_compat
""", 1)
open(p, 'w').write(s)
EOP
cmake -S "$P" -B "$WK/petb" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
  -DCMAKE_PREFIX_PATH="$TPL" -DBUILD_SHARED_LIBS=ON > "$WK/petcfg.log" 2>&1 || { tail -20 "$WK/petcfg.log"; fail "petaca configure failed"; }
cmake --build "$WK/petb" --target petaca --parallel "$NPROC" > "$WK/petbld.log" 2>&1 || { tail -20 "$WK/petbld.log"; fail "petaca build failed"; }
rm -f "$OV"/lib/libpetaca.so*
cp -a "$WK"/petb/src/libpetaca.so* "$OV/lib/"
for m in "$WK"/petb/src/mod_files/*.mod; do rm -f "$OV/lib/$(basename "$m")"; cp "$m" "$OV/lib/"; done

########################################################################
# Configure and build Truchas from the candidate tree.
########################################################################
export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="$OV"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 \
  || { grep -B5 -A3 "Error" "$SCRATCH/build.log" | head -60; fail "build failed"; }
EXE="$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE=$(find "$TRUCHAS_BUILD_DIR/src/truchas" -maxdepth 1 -type f -name 't-*' -perm -u+x | head -1)
fi
[[ -n "$EXE" && -x "$EXE" ]] || fail "truchas executable not found"

########################################################################
# Test decks
########################################################################
CASES="$SCRATCH/cases"
mkdir -p "$CASES"

common_head() {  # $1 = number of species
cat <<EOF
&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 10
  y_axis%coarse_grid = 0.0, 3.0
  y_axis%intervals   = 2
  z_axis%coarse_grid = 0.0, 0.5
  z_axis%intervals   = 1
/
&OUTPUTS
  output_t = 0.0, 50.0
  output_dt = 50.0
/
&PHYSICS
  materials = 'stuff'
  species_transport = .true.
  number_of_species = $1
/
&DIFFUSION_SOLVER
  abs_conc_tol       = 0.0
  rel_conc_tol       = 1.0e-5
  nlk_tol            = 1.0e-3
  nlk_preconditioner = 'ssor'
/
&NUMERICS
  dt_init = 1.0d-4
  dt_min  = 1.0d-9
  dt_grow = 5.0
  dt_max  = 5.0
/
EOF
}

one_species_tail() {
cat <<'EOF'
&SPECIES_BC
  name = 'sides'
  face_set_ids = 3, 4, 5, 6
  type = 'flux'
  flux = 0.0
/
&BODY
  surface_name = 'background'
  material_name = 'stuff'
  temperature = 0.0
  phi = 0.0
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  diffusivity(1) = 1.0
/
EOF
}

# Deck A: single species, constant MTC on the x=1 face.
mk_single() {  # $1=name  $2=right-BC body
  { common_head 1
    cat <<'EOF'
&SPECIES_BC
  name = 'left'
  face_set_ids = 1
  type = 'concentration'
  conc = 1.0
/
EOF
    printf '&SPECIES_BC\n  name = %s\n  face_set_ids = 2\n%s\n/\n' "'right'" "$2"
    one_species_tail
  } > "$CASES/$1.inp"
}

mk_single caseA "  type = 'mtc'
  mtc = 2.0
  ambient_conc = 0.0"

# Deck B: two species, function-valued MTC (upper-case TYPE) on x=1 for comp 1,
# constant MTC on x=0 for comp 2.
{ common_head 2
cat <<'EOF'
&SPECIES_BC
  name = 'c1-left'
  face_set_ids = 1
  comp = 1
  type = 'concentration'
  conc = 1.0
/
&SPECIES_BC
  name = 'c1-right'
  face_set_ids = 2
  comp = 1
  type = 'MTC'
  mtc_func = 'h1'
  ambient_conc_func = 'ca1'
/
&SPECIES_BC
  name = 'c1-sides'
  face_set_ids = 3, 4, 5, 6
  comp = 1
  type = 'flux'
  flux = 0.0
/
&SPECIES_BC
  name = 'c2-left'
  face_set_ids = 1
  comp = 2
  type = 'mtc'
  mtc = 3.0
  ambient_conc = 2.0
/
&SPECIES_BC
  name = 'c2-right'
  face_set_ids = 2
  comp = 2
  type = 'concentration'
  conc = 0.0
/
&SPECIES_BC
  name = 'c2-sides'
  face_set_ids = 3, 4, 5, 6
  comp = 2
  type = 'flux'
  flux = 0.0
/
&FUNCTION
  name = 'h1'
  type = 'polynomial'
  poly_coefficients = 4.0
  poly_exponents(:,1) = 0, 1, 0, 0
/
&FUNCTION
  name = 'ca1'
  type = 'polynomial'
  poly_coefficients = 0.5
  poly_exponents(:,1) = 0, 1, 0, 0
/
&BODY
  surface_name = 'background'
  material_name = 'stuff'
  temperature = 0.0
  phi = 0.0, 0.0
/
&MATERIAL
  name = 'stuff'
  density = 1.0
  diffusivity(1) = 0.5
  diffusivity(2) = 1.5
/
EOF
} > "$CASES/caseB.inp"

# Deck C/D: stiff MTC vs. Dirichlet reference (preconditioner effectiveness).
mk_single caseC "  type = 'mtc'
  mtc = 1.0e5
  ambient_conc = 0.25"
mk_single caseD "  type = 'concentration'
  conc = 0.25"

# Error decks
mk_single errBothMtc "  type = 'mtc'
  mtc = 2.0
  mtc_func = 'h'
  ambient_conc = 0.0"
mk_single errNoMtc "  type = 'mtc'
  ambient_conc = 0.0"
mk_single errBothAmb "  type = 'mtc'
  mtc = 2.0
  ambient_conc = 0.0
  ambient_conc_func = 'h'"
mk_single errNoAmb "  type = 'mtc'
  mtc = 2.0"
for e in errBothMtc errNoMtc errBothAmb errNoAmb; do
  cat >> "$CASES/$e.inp" <<'EOF'
&FUNCTION
  name = 'h'
  type = 'polynomial'
  poly_coefficients = 1.0
  poly_exponents(:,1) = 0, 0, 0, 0
/
EOF
done
# Overlap: an extra Dirichlet BC on the same face set as the MTC BC.
mk_single errOverlap "  type = 'mtc'
  mtc = 2.0
  ambient_conc = 0.0
/
&SPECIES_BC
  name = 'dup'
  face_set_ids = 2
  type = 'concentration'
  conc = 0.0"
# Overlap: flux BC face sets include the MTC face set.
mk_single errOverlap2 "  type = 'mtc'
  mtc = 2.0
  ambient_conc = 0.0"
sed -i "s/face_set_ids = 3, 4, 5, 6/face_set_ids = 3, 4, 5, 6, 2/" "$CASES/errOverlap2.inp"
# Incomplete coverage must still be diagnosed.
mk_single errIncomplete "  type = 'mtc'
  mtc = 2.0
  ambient_conc = 0.0"
sed -i "s/face_set_ids = 3, 4, 5, 6/face_set_ids = 3, 4, 5/" "$CASES/errIncomplete.inp"

run_case() {  # $1 = case name; returns truchas exit status
  local d="$CASES/run_$1"
  mkdir -p "$d"
  cp "$CASES/$1.inp" "$d/"
  ( cd "$d" && timeout 600 mpirun -np 1 "$EXE" -f "$1.inp" > stdout.txt 2>&1 )
}

H5PY_CHECK=$(cat <<'EOF'
import sys, h5py, numpy as np
path, kind = sys.argv[1], sys.argv[2]
f = h5py.File(path, 'r')
x = f['Meshes/DEFAULT/Nodal Coordinates'][:]
c = f['Meshes/DEFAULT/Element Connectivity'][:]
xc = x[c - c.min()].mean(axis=1)[:, 0] if c.min() >= 0 else None
ser = f['Simulations/MAIN/Series Data']
last = sorted(ser.keys(), key=lambda k: int(k.split()[-1]))[-1]
s = ser[last]
t = float(s.attrs['time'])
cyc = int(s.attrs['cycle'])
if abs(t - 50.0) > 1e-6:
    print("final time %g != 50" % t); sys.exit(2)
def chk(name, exact, tol=1e-6):
    v = s[name][:]
    err = np.abs(v - exact).max()
    print("%s max err %.3e" % (name, err))
    if not np.isfinite(err) or err > tol:
        sys.exit(3)
if kind == 'A':
    chk('phi1', 1.0 - (2.0/3.0)*xc)
elif kind == 'B':
    chk('phi1', 1.0 - (2.0/4.5)*xc)
    chk('phi2', (4.0/3.0)*(1.0 - xc))
elif kind == 'C':
    h = 1.0e5
    chk('phi1', 1.0 - h*(1.0 - 0.25)/(1.0 + h)*xc)
elif kind == 'D':
    chk('phi1', 1.0 - 0.75*xc)
print("CYCLE %d" % cyc)
EOF
)

check_ok() {  # $1 case, $2 kind
  run_case "$1" || { tail -20 "$CASES/run_$1/stdout.txt"; fail "$1: truchas run failed"; }
  local h5="$CASES/run_$1/$1_output/$1.h5"
  [[ -f "$h5" ]] || fail "$1: no output file"
  python3 -c "$H5PY_CHECK" "$h5" "$2" > "$CASES/run_$1/check.txt" 2>&1 \
    || { cat "$CASES/run_$1/check.txt"; fail "$1: solution check failed"; }
  cat "$CASES/run_$1/check.txt"
}

check_err() {  # $1 case: must terminate abnormally during setup
  if run_case "$1"; then
    fail "$1: invalid input was accepted (run terminated normally)"
  fi
  if grep -qi "^ *truchas terminated normally" "$CASES/run_$1/stdout.txt"; then
    fail "$1: invalid input was accepted"
  fi
  if grep -qE "^ *[0-9]+: t = " "$CASES/run_$1/stdout.txt"; then
    fail "$1: invalid input not rejected before time stepping"
  fi
  if grep -qiE "Segmentation|SIGSEGV|backtrace" "$CASES/run_$1/stdout.txt"; then
    fail "$1: crashed instead of reporting an input error"
  fi
  echo "$1: rejected as expected"
}

echo "== steady-state checks"
check_ok caseA A
check_ok caseB B
check_ok caseD D
check_ok caseC C
CC=$(sed -n 's/^CYCLE //p' "$CASES/run_caseC/check.txt")
CD=$(sed -n 's/^CYCLE //p' "$CASES/run_caseD/check.txt")
echo "stiff MTC cycles=$CC  dirichlet cycles=$CD"
python3 -c "import sys; sys.exit(0 if $CC <= 1.15*$CD else 1)" \
  || fail "stiff MTC case needs far more steps than the equivalent Dirichlet case (preconditioner contribution missing?)"

echo "== input validation checks"
for e in errBothMtc errNoMtc errBothAmb errNoAmb errOverlap errOverlap2 errIncomplete; do
  check_err "$e"
done

echo PASS
exit 0
