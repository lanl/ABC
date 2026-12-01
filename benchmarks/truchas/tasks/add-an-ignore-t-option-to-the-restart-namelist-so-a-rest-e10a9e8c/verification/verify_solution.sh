#!/bin/bash
# Hidden verifier: RESTART namelist ignore_t option.
set -euo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas source tree at $SRC"

# ---------------------------------------------------------------------------
# Build (legacy 2013 tree: serial build with compatibility settings for gcc 11)
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
BLD="$SCRATCH/build"
EXT="$SCRATCH/external-install"
mkdir -p "$TREE" "$BLD" "$SCRATCH/fakepy"
( cd "$SRC" && tar --exclude=./.git --exclude=./install -cf - . ) | ( cd "$TREE" && tar -xf - )
touch "$SCRATCH/fakepy/Python.h"

# gfortran 11 compatibility for the vendored pgslib (no-op if already fixed)
sed -i 's/INTERFACE OPERATOR (\.EQ\.)/INTERFACE OPERATOR (==)/' \
  "$TREE/src/packages/pgslib/src/interface/globals/pgslib_type_module.F" 2>/dev/null || true

NUMPY_INC="$(python3 -c 'import numpy; print(numpy.get_include())' 2>/dev/null || echo /usr/include)"
NUMPY_VER="$(python3 -c 'import numpy; print(numpy.__version__)' 2>/dev/null || echo 1.0)"
PYLIB="$(ls /usr/lib/x86_64-linux-gnu/libpython3*.so* 2>/dev/null | head -n1 || true)"
[[ -n "$PYLIB" ]] || PYLIB=/usr/lib/libpython3.so

cat > "$SCRATCH/cache.cmake" <<CEOF
set(CMAKE_Fortran_FLAGS "-O -ffree-line-length-none -std=legacy -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "")
set(CMAKE_C_FLAGS "-std=gnu99 -DpgiFortran" CACHE STRING "")
set(ENABLE_MPI False CACHE BOOL "")
set(ENABLE_ExternalSearch False CACHE BOOL "")
set(TruchasExternal_INSTALL_PREFIX "$EXT" CACHE PATH "")
set(PYTHON_EXECUTABLE /usr/bin/python3 CACHE FILEPATH "")
set(PYTHON_include_DIR "$SCRATCH/fakepy" CACHE PATH "")
set(PYTHON_LIBRARY "$PYLIB" CACHE FILEPATH "")
set(NUMPY_INCLUDE_DIRS "$NUMPY_INC" CACHE PATH "")
set(NUMPY_VERSION "$NUMPY_VER" CACHE STRING "")
set(Truchas_PREPROCESSOR "cpp;-traditional-cpp" CACHE STRING "")
set(UbikSolve_PREPROCESSOR "cpp;-traditional-cpp" CACHE STRING "")
set(PGSLib_PREPROCESSOR "cpp;-std=c99;-C;-nostdinc" CACHE STRING "")
CEOF

JOBS="${BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}"
(( JOBS > 64 )) && JOBS=64

echo "verify: configuring" >&2
cmake -S "$TREE" -B "$BLD" -G "Unix Makefiles" -C "$SCRATCH/cache.cmake" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$SCRATCH/inst" \
  -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
  -DBLA_VENDOR=Generic > "$SCRATCH/configure.log" 2>&1 \
  || { tail -n 40 "$SCRATCH/configure.log" >&2; fail "configure failed"; }

echo "verify: building externals" >&2
( cd "$BLD" && make hdf5-download > "$SCRATCH/ext0.log" 2>&1 ) || { tail -n 40 "$SCRATCH/ext0.log" >&2; fail "hdf5 download step failed"; }
for f in "$BLD"/external/hdf5/*source/config/gnu-flags; do
  [[ -f "$f" ]] && sed -i 's/ -ansi / /' "$f"
done
( cd "$BLD" && env -u MAKEFLAGS make -j1 hypre > "$SCRATCH/ext1.log" 2>&1 ) || { tail -n 40 "$SCRATCH/ext1.log" >&2; fail "hypre build failed"; }

echo "verify: building truchas" >&2
( cd "$BLD" && make -j"$JOBS" truchas_exe write_restart > "$SCRATCH/build.log" 2>&1 ) \
  || { grep -n -B2 -A6 "Error" "$SCRATCH/build.log" | head -n 80 >&2; fail "truchas build failed"; }

TRUCHAS="$(ls "$BLD"/src/truchas/t-* 2>/dev/null | head -n1 || true)"
WRITER="$BLD/src/tools/post_processors/write_restart"
[[ -x "$TRUCHAS" ]] || fail "truchas executable not found"
[[ -x "$WRITER" ]] || fail "write_restart executable not found"

# ---------------------------------------------------------------------------
# Scenario: ds11 diffusion problem; restart from cycle 45
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run"
mkdir -p "$RUN"
TD="$TREE/test/restart"
[[ -f "$TD/ds11.inp" ]] || fail "test/restart/ds11.inp missing"
cp "$TD"/*.g "$RUN"/

mkcase() { # name, extra namelist text
  mkdir -p "$RUN/$1"
  cp "$RUN"/*.g "$RUN/$1"/
  { cat "$TD/ds11.inp"; printf '\n%s\n' "$2"; } > "$RUN/$1/ds11.inp"
}
runcase() { # name, [restart file]
  local d="$RUN/$1"
  local ropt=()
  [[ $# -ge 2 ]] && ropt=("-r:$2")
  ( cd "$d" && timeout 900 "$TRUCHAS" -o:out "${ropt[@]}" ds11.inp > run.log 2>&1 ) \
    || { tail -n 30 "$d/run.log" >&2; [[ -d "$d/out" ]] && tail -n 30 "$d"/out/*.log >&2 || true; fail "truchas run '$1' failed"; }
  ls "$d"/out/*.h5 > /dev/null 2>&1 || fail "no h5 output for run '$1'"
}

echo "verify: base run" >&2
mkcase base ""
runcase base
( cd "$RUN" && "$WRITER" -n 45 -o restart.45 base/out/ds11.h5 > writer.log 2>&1 ) || { cat "$RUN/writer.log" >&2; fail "write_restart failed"; }
[[ -s "$RUN/restart.45" ]] || fail "restart file not produced"

echo "verify: restart runs" >&2
mkcase default ""
runcase default "$RUN/restart.45"
mkcase explicit_false $'&RESTART\n  ignore_t = .false.\n/'
runcase explicit_false "$RUN/restart.45"
mkcase ignore_t $'&RESTART\n  ignore_t = .true.\n/'
runcase ignore_t "$RUN/restart.45"
mkcase ignore_both $'&RESTART\n  ignore_t = .true.\n  ignore_dt = .true.\n/'
runcase ignore_both "$RUN/restart.45"

# ---------------------------------------------------------------------------
# Assertions on the HDF5 output series
# ---------------------------------------------------------------------------
if ! python3 - "$RUN" <<'PYEOF'

import sys, glob, os
import numpy as np
import h5py

run = sys.argv[1]
errors = []

def first_series(case):
    try:
        fn = sorted(glob.glob(os.path.join(run, case, 'out', '*.h5')))[0]
        f = h5py.File(fn, 'r')
        sd = f['Simulations/MAIN/Series Data']
        names = sorted(sd.keys(), key=lambda s: int(s.split()[-1]))
        allser = [sd[n] for n in names]
    except Exception as e:
        print("verify: run '%s' produced no usable output series (%s); see its log" % (case, e), file=sys.stderr)
        sys.exit(1)
    if not allser:
        print("verify: run '%s' produced no output series" % case, file=sys.stderr)
        sys.exit(1)
    return f, allser

def attr(g, k):
    return np.asarray(g.attrs[k]).ravel()[0]

fb, base = first_series('base')
# restart-file state = base series at cycle 45
b45 = [g for g in base if int(attr(g, 'cycle')) == 45]
if not b45:
    print("verify: base run has no cycle-45 series", file=sys.stderr); sys.exit(1)
b45 = b45[0]
t_r = float(attr(b45, 'time')); dt_r = float(attr(b45, 'time step'))
temp_r = np.array(b45['Z_TEMP'])
temp_init = np.array(base[0]['Z_TEMP'])
dt_init = float(attr(base[0], 'time step'))
if not (t_r > 1.0):
    errors.append("unexpected restart time %g" % t_r)

def check_restarted(case, expect_t, expect_cycle, expect_dt):
    f, ser = first_series(case)
    s1 = ser[0]
    t1 = float(attr(s1, 'time')); c1 = int(attr(s1, 'cycle')); d1 = float(attr(s1, 'time step'))
    print("verify: %-15s first series: cycle=%d t=%.9g dt=%.9g" % (case, c1, t1, d1), file=sys.stderr)
    if c1 != expect_cycle:
        errors.append("%s: initial cycle %d, expected %d" % (case, c1, expect_cycle))
    if abs(t1 - expect_t) > 1e-10 * max(1.0, abs(expect_t)):
        errors.append("%s: initial time %.12g, expected %.12g" % (case, t1, expect_t))
    if abs(d1 - expect_dt) > 1e-8 * max(1.0, abs(expect_dt)):
        errors.append("%s: initial dt %.12g, expected %.12g" % (case, d1, expect_dt))
    T1 = np.array(s1['Z_TEMP'])
    if T1.shape != temp_r.shape or not np.allclose(T1, temp_r, rtol=1e-10, atol=1e-10):
        errors.append("%s: initial temperature field is not the restart-file state" % case)
    # the run must actually proceed to the end time of the deck (2.5)
    tlast = float(attr(ser[-1], 'time'))
    if tlast < 2.5 - 1e-6:
        errors.append("%s: run ended at t=%g, expected to reach 2.5" % (case, tlast))
    if len(ser) < 2:
        errors.append("%s: too few output series" % case)

if np.allclose(temp_r, temp_init):
    errors.append("restart state indistinguishable from initial state (scenario broken)")

check_restarted('default',        t_r, 45, dt_r)
check_restarted('explicit_false', t_r, 45, dt_r)
check_restarted('ignore_t',       0.0, 0,  dt_r)
check_restarted('ignore_both',    0.0, 0,  dt_init)

# with ignore_t the clock restarts at 0, so the deck's output time 1.5 must
# produce a series near t=1.5 at a cycle number counted from 0
f, ser = first_series('ignore_t')
times = [float(attr(g, 'time')) for g in ser]
if not any(abs(t - 1.5) < 0.1 for t in times):
    errors.append("ignore_t: no output near t=1.5 (times=%s)" % times)

if errors:
    for e in errors:
        print("verify: " + e, file=sys.stderr)
    sys.exit(1)
PYEOF
then
  fail "behavioural checks failed"
fi

echo PASS
