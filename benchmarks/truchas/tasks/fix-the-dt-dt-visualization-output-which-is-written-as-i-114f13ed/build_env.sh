#!/bin/bash
# Prepare the environment: the prebuilt TPL stack lacks the Chaco graph
# partitioning library that Truchas' CMake configuration requires. Build it
# from the SEACAS sources shipped in the image and install it into the TPL
# prefix so that /opt/truchas-tools/configure-truchas.sh can find it.
set -euo pipefail

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco

if [[ -f "$TPL/lib/libchaco.a" || -f "$TPL/lib/libchaco.so" ]]; then
  echo "Chaco already present in $TPL/lib"
  exit 0
fi
if [[ ! -d "$CHACO_SRC" ]]; then
  echo "WARNING: Chaco sources not found at $CHACO_SRC; skipping" >&2
  exit 0
fi

CC=gcc-11
command -v "$CC" >/dev/null 2>&1 || CC=gcc
work="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
trap 'rm -rf "$work"' EXIT
(
  cd "$CHACO_SRC"
  for d in */; do
    [[ -f "$d/CMakeLists.txt" ]] || continue
    for f in $(grep -o '[A-Za-z0-9_]*\.c' "$d/CMakeLists.txt"); do
      echo "$d$f"
    done
  done
) > "$work/list"
( cd "$CHACO_SRC" && xargs -P "$(getconf _NPROCESSORS_ONLN)" -I{} sh -c \
    "$CC"' -O2 -fPIC -w -Imain -Iutil -c {} -o '"$work"'/$(echo {} | tr / _).o' < "$work/list" )
mkdir -p "$TPL/lib"
ar rcs "$TPL/lib/libchaco.a" "$work"/*.o
echo "Installed $TPL/lib/libchaco.a"
