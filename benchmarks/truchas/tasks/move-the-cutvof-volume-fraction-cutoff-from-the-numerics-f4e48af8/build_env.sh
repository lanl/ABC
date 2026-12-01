#!/bin/bash
# Prepare the Truchas build environment.
# The prebuilt TPL prefix lacks libchaco, which Truchas' CMake configuration
# requires. Build it from the Chaco sources vendored in the TPL build tree.
set -euo pipefail

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

have_chaco() {
  ls "$TPL"/lib/libchaco.* >/dev/null 2>&1 || ls "$TPL"/lib64/libchaco.* >/dev/null 2>&1
}

if have_chaco; then
  echo "libchaco already present in $TPL"
  exit 0
fi

CSRC=""
for d in /opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco; do
  [[ -f $d/main/chaco.h ]] && CSRC=$d && break
done
if [[ -z $CSRC ]]; then
  CSRC=$(find / -path /proc -prune -o -type f -path '*libraries/chaco/main/chaco.h' -print 2>/dev/null | head -n1 | xargs -r dirname | xargs -r dirname || true)
fi
if [[ -z $CSRC || ! -d $CSRC ]]; then
  echo "Chaco sources not found; cannot build libchaco" >&2
  exit 1
fi

CC=gcc-11
command -v $CC >/dev/null 2>&1 || CC=gcc
OBJ=$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")
trap 'rm -rf "$OBJ"' EXIT
i=0
while IFS= read -r f; do
  i=$((i+1))
  $CC -O2 -fPIC -w -I"$CSRC/main" -I"$CSRC/util" -c "$f" -o "$OBJ/obj$i.o"
done < <(find "$CSRC" -name '*.c' ! -path '*/main/main.c' | sort)
mkdir -p "$TPL/lib"
ar rcs "$TPL/lib/libchaco.a" "$OBJ"/*.o
echo "built $TPL/lib/libchaco.a"
