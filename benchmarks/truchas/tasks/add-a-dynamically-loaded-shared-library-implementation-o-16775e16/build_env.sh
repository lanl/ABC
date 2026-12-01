#!/bin/bash
# The image is self-contained. The only gap is that the TPL stack has no Chaco
# library, which the Truchas CMake configure step insists on finding; provide
# an empty stub so configure succeeds when CHACO_ROOT points at it.
set -euo pipefail
STUB=/tmp/chaco-stub
mkdir -p "$STUB/lib"
if [[ ! -f "$STUB/lib/libchaco.a" ]]; then
  echo 'void chaco_stub_symbol(void){}' > "$STUB/stub.c"
  gcc -c "$STUB/stub.c" -o "$STUB/stub.o"
  ar rcs "$STUB/lib/libchaco.a" "$STUB/stub.o"
fi
exit 0
