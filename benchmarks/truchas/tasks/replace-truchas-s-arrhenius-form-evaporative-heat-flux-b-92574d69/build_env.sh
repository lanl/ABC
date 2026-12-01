#!/bin/bash
# Provide the Chaco library missing from the prebuilt TPL stack so that
# configure-truchas.sh can succeed. Built from the vendored SEACAS source.
set -euo pipefail
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if [[ -e $TPL/lib/libchaco.so || -e $TPL/lib/libchaco.a ]]; then
  exit 0
fi
CSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
if [[ ! -d $CSRC ]]; then
  echo "build_env: Chaco source not found; skipping" >&2
  exit 0
fi
OBJ="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
n=0
while IFS= read -r c; do
  n=$((n+1))
  gcc-11 -O2 -fPIC -w -I"$CSRC/main" -I"$CSRC/util" -c "$c" -o "$OBJ/o$n.o" &
done < <(find "$CSRC" -name '*.c' ! -path '*/main/main.c')
wait
gcc-11 -shared -o "$TPL/lib/libchaco.so" "$OBJ"/*.o -lm
rm -rf "$OBJ"
echo "build_env: installed $TPL/lib/libchaco.so"
