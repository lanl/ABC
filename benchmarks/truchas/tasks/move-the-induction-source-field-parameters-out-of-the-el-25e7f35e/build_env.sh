#!/bin/bash
# Ensure a Chaco library is available to the Truchas CMake configure step.
# The prebuilt TPL prefix lacks libchaco; build it from the SEACAS sources
# shipped in the image if needed.
set -euo pipefail
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if ls "$TPL"/lib/libchaco.* >/dev/null 2>&1; then
  echo "libchaco already present"; exit 0
fi
D=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
if [[ ! -d $D ]]; then
  echo "Chaco sources not found; skipping" >&2; exit 0
fi
W="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
i=0
while IFS= read -r f; do
  i=$((i+1))
  gcc -O2 -fPIC -w -I"$D/main" -I"$D/util" -c "$f" -o "$W/o$i.o"
done < <(find "$D" -name '*.c' ! -path '*/main/main.c' | sort)
gcc -shared -o "$W/libchaco.so" "$W"/*.o -lm
mkdir -p "$TPL/lib"
cp "$W/libchaco.so" "$TPL/lib/libchaco.so"
rm -rf "$W"
echo "installed $TPL/lib/libchaco.so"
