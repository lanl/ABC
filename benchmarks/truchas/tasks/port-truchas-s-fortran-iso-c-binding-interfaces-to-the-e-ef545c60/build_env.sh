#!/bin/bash
# Environment setup for the Truchas ExodusII 8.x API port task.
#
# The container's TPL prefix (/opt/truchas-tpl) installs HDF5 as
# libtruchas-hdf5*.so and provides no Chaco library, so a plain Truchas
# configure fails for reasons unrelated to this task.  Create a convenience
# overlay prefix at /tmp/truchas-tpl-overlay that fixes both, so the solver can
# configure with TRUCHAS_TPL_DIR=/tmp/truchas-tpl-overlay.  Nothing in /opt is
# modified.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
[[ -d $TPL ]] || TPL=/opt/truchas-tpl
OV=/tmp/truchas-tpl-overlay

rm -rf "$OV"
mkdir -p "$OV/lib"
for f in "$TPL"/*; do
  [[ $(basename "$f") == lib ]] && continue
  ln -s "$f" "$OV/"
done
for f in "$TPL"/lib/*; do ln -s "$f" "$OV/lib/"; done
[[ -e $OV/lib/libhdf5.so ]] || ln -s "$TPL/lib/libtruchas-hdf5.so" "$OV/lib/libhdf5.so"
[[ -e $OV/lib/libhdf5_hl.so ]] || ln -s "$TPL/lib/libtruchas-hdf5_hl.so" "$OV/lib/libhdf5_hl.so"
if [[ ! -e $OV/lib/libchaco.so ]]; then
  printf 'int interface(void){return 0;}\n' > "$OV/chaco_stub.c"
  gcc-11 -shared -fPIC -o "$OV/lib/libchaco.so" "$OV/chaco_stub.c"
fi
echo "TPL overlay ready at $OV"
