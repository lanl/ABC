#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then
  SRC="$SRC/truchas"
fi
[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas source tree at $SRC"

if [[ $(id -u) -eq 0 ]]; then
  export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
fi

WORK="$SCRATCH/src"
mkdir -p "$WORK"
rsync -a --exclude=.git "$SRC"/ "$WORK"/ || fail "copy of source tree failed"

base64 -d > "$SCRATCH/decks.tgz" <<'B64EOF'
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
VapSlapUpSpVqUpVqlKVqvR7Tf8D1x2IBwBAAQA=
B64EOF
tar xzf "$SCRATCH/decks.tgz" -C "$WORK" || fail "could not unpack hidden decks"

export TRUCHAS_SOURCE_DIR="$WORK"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -iE 'error' "$SCRATCH/build.log" | head -40; fail "build failed"; }

EXE="$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE=$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1)
fi
[[ -x "$EXE" ]] || fail "truchas executable not found"

TESTS='^(em1|em2|em3|ds10|ds11|RestartSuite|sloshing-flow|contact-box-open|contact-box-close|contact-0|contact-1|contact-2|ustruc-ldrd|ustruc-gl-temp|ustruc-gl-frac|ustruc-gl-both|vfrad-moving|void|test_rade-1p)$'
NLIST=$(/opt/truchas-tools/test-truchas.sh -N -R "$TESTS" 2>/dev/null | grep -cE '^ *Test +#')
[[ "$NLIST" -eq 19 ]] || fail "expected 19 regression tests to be registered, found $NLIST"
/opt/truchas-tools/test-truchas.sh -R "$TESTS" > "$SCRATCH/ctest.log" 2>&1
rc=$?
grep -E 'Test +#|tests passed' "$SCRATCH/ctest.log"
[[ $rc -eq 0 ]] || { grep -E 'Failed|FAIL|ERROR|FATAL' "$SCRATCH/ctest.log" | head -40; fail "regression tests failed"; }

# Direct runs of hand-made decks: fatal-input cases must terminate abnormally.
CASE="$SCRATCH/case"
mkdir -p "$CASE"
cp "$WORK/test/em1/em-qcyl-hex-void.gen" "$WORK/test/em1/em-qcyl-tet.gen" "$CASE"/
sed -n '/^&PHYSICS/,$p' "$WORK/test/em1/em1.inp" > "$CASE/body.txt"
[[ -s "$CASE/body.txt" ]] || fail "could not build case body"

HEX="&MESH
  mesh_file = 'em-qcyl-hex-void.gen'
  coord_scale_factor = 0.01
/
"
TET="&MESH
  mesh_type = 'electromagnetics'
  mesh_file = 'em-qcyl-tet.gen'
  coord_scale_factor = 0.01
/
"

mkdeck() { local n=$1; shift; { printf 'verify deck %s\n\n' "$n"; printf '%s\n' "$@"; cat "$CASE/body.txt"; } > "$CASE/$n.inp"; }

run_deck() {
  local n=$1
  ( cd "$CASE" && timeout 300 mpiexec -n 1 "$EXE" -o:"out_$n" "$n.inp" ) > "$CASE/$n.log" 2>&1
}

expect_ok() {
  local n=$1
  run_deck "$n"; local r=$?
  if [[ $r -ne 0 ]] || ! ls "$CASE/out_$n"/*.h5 >/dev/null 2>&1; then
    tail -20 "$CASE/$n.log"; fail "deck '$n' should run successfully (rc=$r)"
  fi
  echo "ok: $n runs"
}

expect_fatal() {
  local n=$1
  run_deck "$n"; local r=$?
  if [[ $r -eq 0 ]] || grep -q 'truchas terminated normally' "$CASE/$n.log"; then
    tail -20 "$CASE/$n.log"; fail "deck '$n' should terminate with a fatal error (rc=$r)"
  fi
  echo "ok: $n rejected: $(grep -m1 -i "fatal" "$CASE/$n.log")"
}

mkdeck good_simplicial "$HEX" "$(printf '%s' "$TET" | sed "s/'electromagnetics'/'simplicial'/")"
expect_ok good_simplicial

mkdeck good_named "$TET" "&MESH
  name = 'extra1'
  mesh_file = 'em-qcyl-hex-void.gen'
/
" "$HEX" "&MESH
  name = 'extra2'
  mesh_type = 'simplicial'
  mesh_file = 'em-qcyl-tet.gen'
/
"
expect_ok good_named

mkdeck bad_type "$HEX" "$(printf '%s' "$TET" | sed "s/'electromagnetics'/'tetrahedral'/")"
expect_fatal bad_type

mkdeck dup_unnamed_unstr "$HEX" "$TET" "$HEX"
expect_fatal dup_unnamed_unstr

mkdeck dup_unnamed_simpl "$HEX" "$TET" "$(printf '%s' "$TET" | sed "s/'electromagnetics'/'simplicial'/")"
expect_fatal dup_unnamed_simpl

mkdeck dup_named "$HEX" "$TET" "&MESH
  name = 'aux'
  mesh_file = 'em-qcyl-hex-void.gen'
/
" "&MESH
  name = 'aux'
  mesh_type = 'simplicial'
  mesh_file = 'em-qcyl-tet.gen'
/
"
expect_fatal dup_named

mkdeck reserved_main "$HEX" "$TET" "&MESH
  name = 'MAIN'
  mesh_file = 'em-qcyl-hex-void.gen'
/
"
expect_fatal reserved_main

mkdeck reserved_em "$HEX" "$TET" "&MESH
  name = 'EM'
  mesh_type = 'simplicial'
  mesh_file = 'em-qcyl-tet.gen'
/
"
expect_fatal reserved_em

mkdeck old_scale "$(printf '%s' "$HEX" | sed 's/coord_scale_factor/coordinate_scale_factor/')" "$TET"
expect_fatal old_scale

mkdeck bad_scale "$HEX" "$(printf '%s' "$TET" | sed 's/= 0.01/= -0.01/')"
expect_fatal bad_scale

mkdeck gap_blocks "$(printf '%s' "$HEX" | sed 's#^/$#  gap_element_blocks = 11\n/#')" "$TET"
grep -q gap_element_blocks "$CASE/gap_blocks.inp" || fail "internal: gap deck malformed"
expect_fatal gap_blocks

echo PASS
