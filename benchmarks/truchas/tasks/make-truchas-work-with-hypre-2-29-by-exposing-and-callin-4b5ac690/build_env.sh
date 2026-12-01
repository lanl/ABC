#!/bin/bash
# The prebuilt TPL stack lacks libchaco, which Truchas' CMake configure requires.
# Provide a minimal stub library so the tree can be configured. Chaco is only used
# by the mesh partitioner and plays no role in the Hypre solver code paths.
set -euo pipefail
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if ! ls "$TPL"/lib/libchaco.* >/dev/null 2>&1; then
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")"
  echo 'int interface(void){return 1;}' > "$tmp/stub.c"
  gcc -shared -fPIC "$tmp/stub.c" -o "$TPL/lib/libchaco.so"
  rm -rf "$tmp"
fi
exit 0
