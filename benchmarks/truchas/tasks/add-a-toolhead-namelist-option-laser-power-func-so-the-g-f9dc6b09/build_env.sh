#!/bin/bash
# Prepares the container so Truchas (2022-era sources) can be built against the
# prebuilt, newer third-party stack in /opt/truchas-tpl:
#   1. builds a Chaco library (from vendored SEACAS sources) into /opt/truchas-tpl/lib
#   2. installs /opt/abc-runner/build-truchas-compat.sh, which copies a Truchas tree to
#      a scratch location, applies small TPL-compatibility edits, and builds it.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
CSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco

if ! ls "$TPL"/lib/libchaco.* >/dev/null 2>&1 && [[ -d $CSRC ]]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/chaco.XXXXXX")
  ( cd "$W"
    for f in $(find "$CSRC" -name '*.c' ! -path '*/main/main.c'); do
      o=$(echo "${f#$CSRC/}" | sed 's|/|_|g; s|\.c$|.o|')
      gcc-11 -O2 -fPIC -w -I"$CSRC/main" -I"$CSRC/util" -c "$f" -o "$o"
      objcopy --redefine-sym interface=chaco_interface_int "$o"
    done
    cat > zz_shim.c <<'C'
#include <stdlib.h>
extern int FREE_GRAPH;
extern int chaco_interface_int(int, int*, int*, int*, float*, float*, float*, float*,
  char*, char*, int*, int, int, int*, double*, int, int, int, int, int, double, long);
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts,
  float *x, float *y, float *z, char *oan, char *ofn, short *assignment,
  int architecture, int ndims_tot, int mesh_dims[3], double *goal,
  int global_method, int local_method, int rqi_flag, int vmax, int ndims,
  double eigtol, long seed)
{
  int i, ierr;
  int *a = (int*) malloc(sizeof(int) * (nvtxs > 0 ? nvtxs : 1));
  FREE_GRAPH = 0;
  for (i = 0; i < nvtxs; i++) a[i] = assignment[i];
  ierr = chaco_interface_int(nvtxs, start, adjacency, vwgts, ewgts, x, y, z, oan, ofn, a,
    architecture, ndims_tot, mesh_dims, goal, global_method, local_method, rqi_flag,
    vmax, ndims, eigtol, seed);
  for (i = 0; i < nvtxs; i++) assignment[i] = (short) a[i];
  free(a);
  return ierr;
}
C
    gcc-11 -O2 -fPIC -c zz_shim.c -o zz_shim.o
    ar rcs "$TPL/lib/libchaco.a" *.o
  ) > "$W/chaco.log" 2>&1 || { cat "$W/chaco.log" >&2; exit 1; }
  rm -rf "$W"
fi

mkdir -p /opt/abc-runner
cat > /opt/abc-runner/build-truchas-compat.sh <<'SH'
#!/bin/bash
# usage: build-truchas-compat.sh [SOURCE_TREE] [WORK_DIR]
# Copies SOURCE_TREE (default /workspace) to WORK_DIR/src (default /tmp/truchas-compat),
# applies TPL-compatibility edits to the copy, configures (Release) and builds the
# truchas executable in WORK_DIR/build.  The original tree is not modified.
# Prints the path of the built executable on success.
set -euo pipefail
SRC=${1:-/workspace}
[[ -f $SRC/CMakeLists.txt ]] || SRC=$SRC/truchas
WORK=${2:-/tmp/truchas-compat}
mkdir -p "$WORK"
rsync -a --delete --exclude .git "$SRC"/ "$WORK/src"/
python3 - "$WORK/src" <<'PY'
import os, re, sys
root = sys.argv[1]
for d, _, fs in os.walk(os.path.join(root, 'src')):
    for f in fs:
        if not f.endswith('.F90'): continue
        p = os.path.join(d, f)
        s = open(p, errors='replace').read()
        t = re.sub(r'\b(params|plist)%name\(\)', r'\1%path()', s)
        if f == 'algebraic_turb_model_type.F90':
            t = re.sub(r"(params%get\('[^']*',\s*this%\w+,\s*)(?!default)([0-9.]+_r8\))", r"\1default=\2", t)
        if t != s: open(p, 'w').write(t)
p = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(p):
    s = open(p).read()
    if 'HYPRE_Initialize' not in s:
        s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD',
                      '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
        s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD',
                      '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
        open(p, 'w').write(s)
PY
export TRUCHAS_SOURCE_DIR=$WORK/src TRUCHAS_BUILD_DIR=$WORK/build TRUCHAS_INSTALL_DIR=$WORK/install
[[ -f $WORK/build/CMakeCache.txt ]] || /opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 \
  || { tail -30 "$WORK/configure.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe TruchasPython > "$WORK/build.log" 2>&1 \
  || { grep -B2 -A8 Error "$WORK/build.log" | head -80 >&2; exit 1; }
ls "$WORK"/build/src/truchas/t-*
SH
chmod +x /opt/abc-runner/build-truchas-compat.sh
