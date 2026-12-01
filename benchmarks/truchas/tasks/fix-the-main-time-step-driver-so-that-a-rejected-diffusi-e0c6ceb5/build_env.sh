#!/bin/bash
# Prepare the container so the Truchas tree can be configured against /opt/truchas-tpl.
# The prebuilt TPL stack lacks the Chaco graph-partitioning library that Truchas'
# CMake configuration requires; build it from the SEACAS sources bundled with the
# TPL build tree and install it into the TPL prefix (found via CMAKE_PREFIX_PATH).
set -uo pipefail

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco

if [[ -f "$TPL/lib/libchaco.so" ]]; then
  echo "libchaco already present in $TPL/lib"
  exit 0
fi

if [[ ! -d "$CHACO_SRC" ]]; then
  echo "Chaco sources not found at $CHACO_SRC; skipping" >&2
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
cd "$CHACO_SRC" || exit 0
i=0
while IFS= read -r f; do
  i=$((i+1))
  gcc-11 -O2 -fPIC -w -Imain -Iutil -c "$f" -o "$work/o$i.o" &
  if (( i % 32 == 0 )); then wait; fi
done < <(find . -name '*.c' ! -name main.c | sort)
wait
gcc-11 -shared -o "$work/libchaco.so" "$work"/o*.o -lm && \
  cp "$work/libchaco.so" "$TPL/lib/libchaco.so" && \
  echo "installed $TPL/lib/libchaco.so"
rm -rf "$work"
exit 0
