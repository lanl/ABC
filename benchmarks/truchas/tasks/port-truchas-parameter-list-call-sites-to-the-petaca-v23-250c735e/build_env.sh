#!/bin/bash
# Provide the Chaco library that Truchas' configure step requires
# (find_package(Chaco)); it is absent from the prebuilt TPL prefix, but its
# source is vendored with the Exodus/SEACAS TPL build tree.
set -euo pipefail
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
CHSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
if ls "$TPL"/lib/libchaco.* >/dev/null 2>&1; then
  echo "libchaco already present in $TPL/lib"
  exit 0
fi
[ -d "$CHSRC" ] || { echo "Chaco source not found at $CHSRC" >&2; exit 1; }
OBJ="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
trap 'rm -rf "$OBJ"' EXIT
for d in "$CHSRC"/*/; do
  d=${d%/}; [ -f "$d/CMakeLists.txt" ] || continue
  for f in $(tr -s ' \t\n()' '\n' < "$d/CMakeLists.txt" | grep '\.c$'); do
    gcc-11 -O2 -fPIC -w -I"$CHSRC/main" -I"$CHSRC/util" -c "$d/$f" \
      -o "$OBJ/$(basename "$d")_${f%.c}.o"
  done
done
mkdir -p "$TPL/lib"
ar rcs "$TPL/lib/libchaco.a" "$OBJ"/*.o
echo "installed $TPL/lib/libchaco.a"
