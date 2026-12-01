#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source tree inside the workspace.
if [ -f "$SRC/CMakeLists.txt" ] && [ -d "$SRC/src/truchas" ]; then
  TSRC="$SRC"
elif [ -f "$SRC/truchas/CMakeLists.txt" ] && [ -d "$SRC/truchas/src/truchas" ]; then
  TSRC="$SRC/truchas"
else
  fail "cannot find Truchas source tree under $SRC"
fi

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

# Chaco is required by configure; build a private copy if the TPL prefix lacks it.
if ! ls "$TPL"/lib/libchaco.* >/dev/null 2>&1 && [ -z "${CHACO_ROOT:-}" ]; then
  CHSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [ -d "$CHSRC" ] || fail "Chaco library unavailable"
  mkdir -p "$SCRATCH/chaco/obj" "$SCRATCH/chaco/lib"
  for d in "$CHSRC"/*/; do
    d=${d%/}; [ -f "$d/CMakeLists.txt" ] || continue
    for f in $(tr -s ' \t\n()' '\n' < "$d/CMakeLists.txt" | grep '\.c$'); do
      gcc-11 -O2 -fPIC -w -I"$CHSRC/main" -I"$CHSRC/util" -c "$d/$f" \
        -o "$SCRATCH/chaco/obj/$(basename "$d")_${f%.c}.o"
    done
  done
  ar rcs "$SCRATCH/chaco/lib/libchaco.a" "$SCRATCH"/chaco/obj/*.o
  export CHACO_ROOT="$SCRATCH/chaco"
fi

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="$TPL"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

# The tree must be configured against the installed Petaca.
grep -q "PETACA" "$SCRATCH/build/CMakeCache.txt" || fail "Petaca not configured"

echo "== build (all targets)"
if ! /opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1; then
  grep -E "Error|error:" "$SCRATCH/build.log" | head -40 || true
  fail "full build failed"
fi

# Key executables must exist.
TBIN=$(ls "$SCRATCH"/build/src/truchas/t-* 2>/dev/null | head -1 || true)
[ -n "$TBIN" ] && [ -x "$TBIN" ] || fail "truchas executable not built"
RBIN=$(find "$SCRATCH/build" -type f -name genre -perm -u+x 2>/dev/null | head -1 || true)
[ -n "$RBIN" ] || fail "RadE executable (genre) not built"

# Must link the installed Petaca library, not a substitute.
for b in "$TBIN" "$RBIN"; do
  ldd "$b" | grep -q "$TPL/lib/libpetaca.so" || fail "$(basename "$b") does not link $TPL/lib/libpetaca.so"
done

echo "== test suite"
LIST="$SCRATCH/list.txt"
/opt/truchas-tools/test-truchas.sh -N > "$LIST" 2>&1 || fail "cannot list tests"
for t in test_rade-1p test_rade-4p vfrad1-patch void htvoid1 ds1 nat-conv; do
  grep -qE "Test +#[0-9]+: ${t}\$" "$LIST" || fail "expected test '$t' is not registered"
done
ntests=$(sed -n 's/^Total Tests: *\([0-9]*\).*/\1/p' "$LIST")
[ -n "$ntests" ] && [ "$ntests" -ge 200 ] || fail "test suite appears truncated ($ntests tests)"

if ! /opt/truchas-tools/test-truchas.sh --timeout 600 > "$SCRATCH/test.log" 2>&1; then
  grep -E "\*\*\*Failed|\(Failed\)|Not Run|Timeout|Exception" "$SCRATCH/test.log" | head -40 || true
  # Retry failing tests once serially to rule out transient oversubscription issues.
  if ! TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh --rerun-failed --timeout 600 > "$SCRATCH/retest.log" 2>&1; then
    grep -E "tests passed|Failed" "$SCRATCH/retest.log" | head -20 || true
    fail "regression tests failed"
  fi
fi
grep -E "tests passed" "$SCRATCH/test.log" || true

echo PASS
