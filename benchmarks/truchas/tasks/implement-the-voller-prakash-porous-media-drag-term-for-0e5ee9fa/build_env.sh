#!/bin/bash
# The prebuilt TPL stack in this image has no Chaco library, which Truchas'
# CMake configuration requires. Provide a minimal stub archive so that
# configure-truchas.sh succeeds. Chaco is only used for multi-rank mesh
# partitioning; serial runs never call it.
set -u
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if [[ -d $TPL/lib ]] && ! ls "$TPL"/lib/libchaco.* >/dev/null 2>&1; then
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
  printf 'int interface(void){return 1;}\n' > "$tmp/stub.c"
  if gcc-11 -c -fPIC "$tmp/stub.c" -o "$tmp/stub.o" 2>/dev/null || gcc -c -fPIC "$tmp/stub.c" -o "$tmp/stub.o"; then
    ar rcs "$TPL/lib/libchaco.a" "$tmp/stub.o" 2>/dev/null || true
  fi
  rm -rf "$tmp"
fi
exit 0
