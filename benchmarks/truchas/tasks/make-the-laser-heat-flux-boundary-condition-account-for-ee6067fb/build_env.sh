#!/bin/bash
# Environment setup for the Truchas oriented-flux task.
#
# The container's prebuilt third-party library stack (/opt/truchas-tpl) is newer
# than this Truchas revision expects, so the stock configure step cannot find
# HDF5/Exodus/Chaco and a few source files need small API-compatibility shims.
# This script installs a helper that copies a source tree, applies those shims to
# the copy, and builds the truchas executable:
#
#   /opt/truchas-tools/compat-build-truchas.sh SRC_TREE WORKDIR
#
# The source tree itself is never modified.
set -euo pipefail
DEST_DIR=/opt/truchas-tools
if ! { [[ -d $DEST_DIR ]] && [[ -w $DEST_DIR ]]; }; then
  echo "warning: $DEST_DIR not writable; skipping helper install" >&2
  exit 0
fi
cat > "$DEST_DIR/compat-build-truchas.sh" <<'HELPER'
#!/bin/bash
# usage: compat-build.sh SRC_TREE WORKDIR
# Copies SRC_TREE to WORKDIR/src, applies compatibility shims for the
# container's newer TPL stack, configures and builds the truchas executable
# in WORKDIR/build.  Prints the path of the executable on the last line.
set -euo pipefail
SRC_IN=$1
WD=$2
mkdir -p "$WD"
WD=$(cd "$WD" && pwd)
S=$WD/src
STUB=$WD/stubs
B=$WD/build
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
rm -rf "$S"
mkdir -p "$S"
tar -C "$SRC_IN" --exclude=.git -cf - . | tar -C "$S" -xf -

# ---- source compatibility shims (petaca/hypre API drift) ----
grep -rlZ --include=*.F90 -E '(params|plist)%name\(\)' "$S/src" | xargs -0 -r sed -i -E 's/(params|plist)%name\(\)/\1%path()/g'
f=$S/src/truchas/flow/algebraic_turb_model_type.F90
[[ -f $f ]] && sed -i -E "s/call params%get\('cmu', this%cmu, 0.05_r8\)/call params%get('cmu', this%cmu, default=0.05_r8)/; s/call params%get\('ke fraction', this%ke_fraction, 0.1_r8\)/call params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" "$f"
f=$S/src/truchas/materials/material_factory.F90
[[ -f $f ]] && sed -i -E "s/call params%get\(pname, flag, stat=stat\)$/call params%get(pname, flag, stat=stat, errmsg=errmsg)/" "$f"
for f in $S/src/truchas/functions/vector_func_factories.F90 $S/src/truchas/functions/scalar_func_factories.F90; do
  [[ -f $f ]] && sed -i -E "s/call plist%get\(param, fname, stat=stat\)$/call plist%get(param, fname, stat=stat, errmsg=errmsg)/" "$f"
done
f=$S/src/truchas/setup/vof/body_factories.F90
[[ -f $f ]] && sed -i -E "s/call params%get\('point-on-plane', x, stat=stat\)$/call params%get('point-on-plane', x, stat=stat, errmsg=errmsg)/" "$f"
f=$S/src/truchas/flow/turbulence_models.F90
if [[ -f $f ]] && ! grep -q compat_errmsg "$f"; then
  sed -i -E "s/call pp%get\('type', model, stat=stat\)$/call pp%get('type', model, stat=stat, errmsg=compat_errmsg)/; s/^(    logical ::off_)$/\1\n    character(:), allocatable :: compat_errmsg/" "$f"
fi
f=$S/src/truchas/solver/hypre_ext.c
if [[ -f $f ]] && ! grep -q HYPRE_Initialized "$f"; then
  sed -i 's/^  int ierr;$/  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();/' "$f"
fi

# ---- TPL discovery stubs ----
mkdir -p "$STUB/bin" "$STUB/lib" "$STUB/include"
ln -sf "$TPL/lib/libtruchas-hdf5.so" "$STUB/lib/libhdf5.so"
ln -sf "$TPL/lib/libtruchas-hdf5_hl.so" "$STUB/lib/libhdf5_hl.so"
cat > "$STUB/bin/h5pcc" <<EOS
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = "-showconfig" ]; then cat $TPL/lib/libhdf5.settings; exit \$?; fi
  if [ "\$a" = "-show" ]; then echo mpicc -I$TPL/include -L$STUB/lib -lhdf5_hl -lhdf5; exit 0; fi
done
exec mpicc "\$@" -I$TPL/include -L$STUB/lib -Wl,-rpath,$TPL/lib -lhdf5_hl -lhdf5
EOS
chmod +x "$STUB/bin/h5pcc"
for h in "$TPL"/include/*; do ln -sf "$h" "$STUB/include/"; done
rm -f "$STUB/include/exodusII.h"
sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$TPL/include/exodusII.h" > "$STUB/include/exodusII.h"
printf '#include <stdio.h>\n#include <stdlib.h>\nint interface(){fprintf(stderr,"chaco partitioner not available in this build; use 1 rank or partitioner=metis\\n");abort();return 1;}\n' > "$STUB/chaco.c"
gcc -shared -fPIC "$STUB/chaco.c" -o "$STUB/lib/libchaco.so"

export TRUCHAS_SOURCE_DIR=$S TRUCHAS_BUILD_DIR=$B TRUCHAS_INSTALL_DIR=$WD/install
/opt/truchas-tools/configure-truchas.sh Release > "$WD/configure1.log" 2>&1 || true
cmake -D HDF5_C_COMPILER_EXECUTABLE="$STUB/bin/h5pcc" \
      -D EXODUS_INCLUDE_DIR="$STUB/include" -D EXODUS_LIBRARY="$TPL/lib/libexodus.so" \
      -D CHACO_LIBRARY="$STUB/lib/libchaco.so" "$B" > "$WD/configure2.log" 2>&1 || { tail -n 30 "$WD/configure2.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WD/build.log" 2>&1 || { grep -E -A5 'Error|FAILED' "$WD/build.log" | head -n 80 >&2; exit 1; }
exe=$(ls "$B"/src/truchas/t-* 2>/dev/null | head -n 1)
[[ -x $exe ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
HELPER
chmod +x "$DEST_DIR/compat-build-truchas.sh"
echo "installed $DEST_DIR/compat-build-truchas.sh"
