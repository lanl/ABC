#!/bin/bash
# Prepare the container so the Truchas tree at the task's starting state can be
# configured and built against the prebuilt TPLs in /opt/truchas-tpl.
#  1. The TPL prefix lacks the Chaco graph partitioner; build it from the
#     vendored SEACAS sources (with a small adapter matching Truchas' C binding)
#     and install libchaco.a into /opt/truchas-tpl/lib.
#  2. The TPL Petaca/HYPRE are newer than this Truchas snapshot expects; apply
#     small, idempotent source-compatibility edits to the Truchas tree.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
SRC=${TRUCHAS_SOURCE_DIR:-/workspace/truchas}
if [[ ! -d $SRC/src/truchas && -d /workspace/src/truchas ]]; then SRC=/workspace; fi
WORK=$(mktemp -d "${TMPDIR:-/tmp}/buildenv.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

if [[ ! -f $TPL/lib/libchaco.a ]]; then
  CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  if [[ ! -f $CHACO_SRC/main/chaco.h ]]; then
    TARBALL=$(ls /opt/src/truchas-tpl/tarfiles/seacas-*.tar.gz | head -1)
    tar xzf "$TARBALL" -C "$WORK" --wildcards '*/packages/seacas/libraries/chaco/*'
    CHACO_SRC=$(dirname "$(dirname "$(find "$WORK" -path '*libraries/chaco/main/chaco.h' | head -1)")")
  fi
  CC=$(command -v gcc-11 || command -v gcc)
  mkdir -p "$WORK/obj"
  ( cd "$CHACO_SRC" && find . -name '*.c' ! -path './main/main.c' | sed 's|^\./||' | \
      xargs -P 16 -I{} sh -c "$CC -O2 -fPIC -w -Dinterface=chaco_interface_int -Imain -Iutil -c {} -o $WORK/obj/\$(echo {} | tr / _).o" )
  cat > "$WORK/shim.c" <<'EOC'
#include <stdlib.h>
extern int FREE_GRAPH;
int chaco_interface_int(int, int*, int*, int*, float*, float*, float*, float*, char*, char*, int*,
  int, int, int*, double*, int, int, int, int, int, double, long);
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts,
  float *x, float *y, float *z, char *oan, char *ofn, short *assignment,
  int arch, int ndims_tot, int mesh_dims[3], double *goal, int gm, int lm,
  int rqi, int vmax, int ndims, double eigtol, long seed)
{
  int *a = (int*) malloc(sizeof(int) * (nvtxs > 0 ? nvtxs : 1));
  int i, ierr;
  FREE_GRAPH = 0;
  for (i = 0; i < nvtxs; i++) a[i] = assignment[i];
  ierr = chaco_interface_int(nvtxs, start, adjacency, vwgts, ewgts, x, y, z, oan, ofn, a,
    arch, ndims_tot, mesh_dims, goal, gm, lm, rqi, vmax, ndims, eigtol, seed);
  for (i = 0; i < nvtxs; i++) assignment[i] = (short) a[i];
  free(a);
  return ierr;
}
EOC
  $CC -O2 -fPIC -c "$WORK/shim.c" -o "$WORK/obj/zz_shim.o"
  ar rcs "$WORK/libchaco.a" "$WORK"/obj/*.o
  cp "$WORK/libchaco.a" "$TPL/lib/libchaco.a"
fi

if [[ -d $SRC/src ]]; then
  grep -rlE '(params|plist)%name\(\)' "$SRC/src" --include='*.F90' 2>/dev/null | \
    xargs -r sed -i -E 's/(params|plist)%name\(\)/\1%path()/g' || true
  F=$SRC/src/truchas/flow/algebraic_turb_model_type.F90
  [[ ! -f $F ]] || sed -i -E "s/call params%get\('(cmu|ke fraction)', (this%[a-z_]+), ([0-9.]+_r8)\)/call params%get('\1', \2, default=\3)/" "$F"
  F=$SRC/src/tools/RadE/patching/re_patch_type.F90
  [[ ! -f $F ]] || sed -i "s/call params%set_name('patches')/call params%set_path('patches')/" "$F"
  F=$SRC/src/truchas/solver/hypre_ext.c
  if [[ -f $F ]] && ! grep -q 'HYPRE_Initialize' "$F"; then
    python3 - "$F" <<'EOP'
import sys
p = sys.argv[1]
s = open(p).read()
for fn in ("HYPRE_IJMatrixCreate(", "HYPRE_IJVectorCreate("):
    s = s.replace("  ierr = " + fn, "  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = " + fn, 1)
open(p, "w").write(s)
EOP
  fi
fi
exit 0
