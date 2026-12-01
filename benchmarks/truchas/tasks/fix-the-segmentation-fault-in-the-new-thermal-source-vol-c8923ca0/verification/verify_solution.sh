#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas source tree at $SRC"

mkdir -p "$SCRATCH/src"
rsync -a --exclude=.git "$SRC/" "$SCRATCH/src/" || fail "copy failed"

base64 -d > "$SCRATCH/overlay.tgz" <<'B64'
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
B64
tar xzf "$SCRATCH/overlay.tgz" -C "$SCRATCH/src" || fail "overlay extract failed"
cp "$SCRATCH/src/test/ds9/ds9.gen" "$SCRATCH/src/test/ts-func/ds9.gen" 2>/dev/null || fail "missing ds9 mesh"
sed -i "s#'../ds9/ds9.gen'#'ds9.gen'#" "$SCRATCH/src/test/ts-func/ts-func.inp"
cat >> "$SCRATCH/src/test/CMakeLists.txt" <<'CM'

add_pytruchas_test(verify-ts-func ts-func/test.py PROCESSORS 4 LABELS DIFFUSION)
CM

export TRUCHAS_SOURCE_DIR="$SCRATCH/src"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Debug > "$SCRATCH/configure.log" 2>&1 \
  || { tail -50 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -n -i "error" "$SCRATCH/build.log" | head -40; fail "build failed"; }

TESTS='^(ds6|ds7|ds9|sloshing-flow|vfrad1|vfrad1-tet|vfrad1-patch|verify-ts-func)$'
n=$(/opt/truchas-tools/test-truchas.sh -N -R "$TESTS" 2>/dev/null | grep -c "Test *#")
[[ "$n" -eq 8 ]] || fail "expected 8 tests, found $n"

/opt/truchas-tools/test-truchas.sh -R "$TESTS" > "$SCRATCH/test.log" 2>&1
rc=$?
tail -30 "$SCRATCH/test.log"
[[ $rc -eq 0 ]] || fail "regression tests failed"
grep -q "100% tests passed" "$SCRATCH/test.log" || fail "not all tests passed"

echo PASS
