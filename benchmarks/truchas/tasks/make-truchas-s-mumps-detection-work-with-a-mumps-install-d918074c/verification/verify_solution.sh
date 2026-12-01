#!/bin/bash
# Hidden verifier: Truchas must configure, build and run with USE_MUMPS=ON
# against a MUMPS installation that provides no CMake package-config files.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f $SRC/CMakeLists.txt && -f $SRC/truchas/CMakeLists.txt ]]; then
  SRC="$SRC/truchas"
fi
TPL_REAL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap '[[ -n ${KEEP:-} ]] || rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

[[ -f $SRC/CMakeLists.txt ]] || fail "no Truchas source tree at $SRC"

# --- Build a TPL prefix view that has no MUMPS CMake package files ---------
VIEW="$SCRATCH/tpl-noconfig"
mkdir -p "$VIEW/cmake"
for d in "$TPL_REAL"/*; do
  b=$(basename "$d")
  [[ $b == cmake ]] && continue
  ln -s "$d" "$VIEW/$b"
done
for f in "$TPL_REAL"/cmake/*; do
  b=$(basename "$f")
  case "$b" in
    MUMPS*|mumps*|FindMUMPS.cmake) ;;
    *) ln -s "$f" "$VIEW/cmake/$b" ;;
  esac
done
if find -L "$VIEW" -maxdepth 4 \( -iname 'MUMPSConfig*.cmake' -o -iname 'mumps-config*.cmake' -o -iname 'MUMPS-targets*.cmake' \) 2>/dev/null | grep -q .; then
  fail "could not hide MUMPS config package"
fi

configure_and_build() {  # $1=tpl dir, $2=build dir, $3=label
  local tpl=$1 bdir=$2 label=$3
  export TRUCHAS_SOURCE_DIR="$SRC" TRUCHAS_BUILD_DIR="$bdir" \
         TRUCHAS_INSTALL_DIR="$bdir-install" TRUCHAS_TPL_DIR="$tpl"
  /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/$label-configure0.log" 2>&1 \
    || { tail -40 "$SCRATCH/$label-configure0.log" >&2; return 1; }
  cmake -S "$SRC" -B "$bdir" -D USE_MUMPS=ON > "$SCRATCH/$label-configure.log" 2>&1 \
    || { tail -40 "$SCRATCH/$label-configure.log" >&2; return 1; }
  grep -q '^USE_MUMPS:BOOL=ON' "$bdir/CMakeCache.txt" || { echo "USE_MUMPS not ON" >&2; return 1; }
  /opt/truchas-tools/build-truchas.sh > "$SCRATCH/$label-build.log" 2>&1 \
    || { grep -n -i -B2 -A5 'error' "$SCRATCH/$label-build.log" | head -60 >&2; return 1; }
  return 0
}

find_exe() {
  local bdir=$1 exe
  exe=$(find "$bdir/src/truchas" -maxdepth 1 -type f -perm -u+x -name 't-*' | head -1)
  [[ -n $exe ]] || exe=$(find "$bdir" -type f -perm -u+x -name 't-linux*' | head -1)
  echo "$exe"
}

check_links() {  # $1=executable
  local exe=$1 lib out
  lib=$(dirname "$exe")/libtruchas.so
  out=$( { ldd "$exe"; [[ -f $lib ]] && ldd "$lib"; } 2>&1 )
  if echo "$out" | grep -q 'not found'; then
    echo "$out" | grep 'not found' >&2; return 1
  fi
  echo "$out" | grep -q 'libdmumps' || { echo "libdmumps not linked" >&2; return 1; }
  echo "$out" | grep -q 'libzmumps' || { echo "libzmumps not linked" >&2; return 1; }
  return 0
}

# --- 1. MUMPS install without CMake config files ----------------------------
B1="$SCRATCH/build-noconfig"
configure_and_build "$VIEW" "$B1" noconfig || fail "configure/build with USE_MUMPS=ON failed for a MUMPS install lacking CMake config files"
EXE1=$(find_exe "$B1")
[[ -x $EXE1 ]] || fail "truchas executable not found (no-config build)"
check_links "$EXE1" || fail "truchas not correctly linked to MUMPS (no-config build)"

# Run the waveguide problem with the MUMPS direct solver and compare to golden.
RUN="$SCRATCH/run"
mkdir -p "$RUN"
WG="$SRC/test/waveguide"
[[ -f $WG/wg1.inp && -f $WG/wg1_golden/fdme-1.vtkhdf ]] || fail "waveguide test data missing"
python3 - "$WG/wg1.inp" "$RUN/wg1.inp" <<'PY' || fail "could not prepare input"
import re, sys
txt = open(sys.argv[1]).read()
m = re.search(r'(?ims)^\s*&FDME_SOLVER\b.*?^\s*/', txt)
assert m, "no FDME_SOLVER namelist"
blk = m.group(0)
lines = []
for ln in blk.splitlines():
    if ln.split('!', 1)[0].strip().lower().startswith('solver_type'):
        continue
    lines.append(ln)
hdr = next(i for i, ln in enumerate(lines) if '&fdme_solver' in ln.lower())
lines.insert(hdr + 1, "  solver_type = 'mumps'")
txt = txt[:m.start()] + "\n".join(lines) + txt[m.end():]
open(sys.argv[2], 'w').write(txt)
PY
( cd "$RUN" && timeout 600 mpirun --oversubscribe -np 2 "$EXE1" wg1.inp > run.log 2>&1 ) \
  || ( cd "$RUN" && rm -rf wg1_output && timeout 600 mpirun -np 2 "$EXE1" wg1.inp > run.log 2>&1 ) \
  || { tail -30 "$RUN/run.log" >&2; fail "truchas run with solver_type='mumps' failed"; }
PYTHONPATH="$B1/src/python" python3 - "$RUN/wg1_output/fdme-1.vtkhdf" "$WG/wg1_golden/fdme-1.vtkhdf" <<'PY' || fail "MUMPS waveguide solution does not match reference"
import sys, numpy as np
from truchas.TruchasEMData import TruchasEMData
t = TruchasEMData(sys.argv[1]).field("|E|")
g = TruchasEMData(sys.argv[2]).field("|E|")
assert t.shape == g.shape, (t.shape, g.shape)
err = np.max(np.abs(t - g)) / np.max(np.abs(g))
print("relative max |E| difference vs golden:", err)
assert np.isfinite(err) and err < 1e-6
PY

# --- 2. Regression: MUMPS install that does ship CMake config files ---------
if find "$TPL_REAL/cmake" -maxdepth 1 -name 'MUMPSConfig.cmake' | grep -q .; then
  B2="$SCRATCH/build-config"
  configure_and_build "$TPL_REAL" "$B2" config || fail "configure/build with USE_MUMPS=ON failed for a MUMPS install with CMake config files"
  EXE2=$(find_exe "$B2")
  [[ -x $EXE2 ]] || fail "truchas executable not found (config build)"
  check_links "$EXE2" || fail "truchas not correctly linked to MUMPS (config build)"
fi

echo PASS
exit 0
