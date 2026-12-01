#!/bin/bash
# Environment setup. The prebuilt TPL stack lacks libchaco, which Truchas'
# configure step requires; build it from the vendored SEACAS sources into the
# TPL prefix so the solver can configure/build. Best effort; never fatal.
set -u
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
if [ ! -e "$TPL/lib/libchaco.so" ] && [ -d "$CHACO_SRC" ] && [ -w "$TPL/lib" ]; then
  obj="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
  ( cd "$CHACO_SRC" && find . -name '*.c' ! -path ./main/main.c -print0 | \
      xargs -0 -P "$(getconf _NPROCESSORS_ONLN)" -I{} sh -c \
      'o=$(printf "%s" "{}" | tr "/." "__"); gcc-11 -O2 -fPIC -w -Imain -Iutil -c "{}" -o "$0/$o.o"' "$obj" ) \
    && gcc-11 -shared -o "$TPL/lib/libchaco.so" "$obj"/*.o -lm \
    || echo "build_env: warning: could not build libchaco" >&2
  rm -rf "$obj"
fi
exit 0
