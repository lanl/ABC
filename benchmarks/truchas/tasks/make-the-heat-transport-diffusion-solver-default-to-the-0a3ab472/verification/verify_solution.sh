#!/bin/bash
# Hidden verifier: DIFFUSION_SOLVER default NLK_PRECONDITIONER -> HYPRE BoomerAMG
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f $SRC/CMakeLists.txt && -d $SRC/src/truchas ]]; then :;
elif [[ -f $SRC/truchas/CMakeLists.txt && -d $SRC/truchas/src/truchas ]]; then SRC="$SRC/truchas";
else echo "cannot locate Truchas source tree under $SRC"; echo FAIL; exit 1; fi
SRC="$(cd "$SRC" && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

# --- compat TPL overlay builder (shared) ---
build_compat_tpl() {
  local C="$1" W
  local TPL=/opt/truchas-tpl SRCS=/opt/src/truchas-tpl/tarfiles
  [[ -f $C/.compat-ok-v1 ]] && return 0
  rm -rf "$C"; mkdir -p "$C/lib" "$C/include"
  W="$(mktemp -d "${TMPDIR:-/tmp}/compat-src.XXXXXX")"
  local d f b
  for d in bin cmake share; do ln -s "$TPL/$d" "$C/$d"; done
  for f in "$TPL"/lib/*; do ln -s "$f" "$C/lib/"; done
  for f in "$TPL"/include/*; do ln -s "$f" "$C/include/"; done
  ln -sf libtruchas-hdf5.so "$C/lib/libhdf5.so"
  ln -sf libtruchas-hdf5_hl.so "$C/lib/libhdf5_hl.so"
  ln -sf libexodus.so "$C/lib/libexoIIv2c.so"
  rm -f "$C/include/exodusII.h"
  sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$TPL/include/exodusII.h" > "$C/include/exodusII.h"
  # HYPRE_Init at load time (required by newer HYPRE)
  cat > "$W/hyctor.c" <<'EOT'
#include "HYPRE_utilities.h"
__attribute__((constructor)) static void truchas_compat_hypre_init(void){ HYPRE_Init(); }
EOT
  rm -f "$C/lib/libtruchas-compat-hyinit.so"
  mpicc -shared -fPIC -I"$TPL/include" "$W/hyctor.c" -o "$C/lib/libtruchas-compat-hyinit.so" \
    -L"$TPL/lib" -Wl,--no-as-needed -lHYPRE -Wl,-rpath,"$TPL/lib"
  # Chaco with the legacy (short assignment, no graph free) interface
  tar -C "$W" -xzf "$SRCS"/seacas-*.tar.gz --wildcards '*/packages/seacas/libraries/chaco'
  local CH; CH="$(echo "$W"/seacas-*/packages/seacas/libraries/chaco)"
  sed -i 's/^#define INTER_FACE interface$/#define INTER_FACE chaco_int_iface/' "$CH/main/chaco.h"
  sed -i 's/^int    FREE_GRAPH                = TRUE;/int    FREE_GRAPH                = FALSE;/' "$CH/main/user_params.c"
  cat > "$W/shortwrap.c" <<'EOT'
#include <stdlib.h>
extern int chaco_int_iface(int, int*, int*, int*, float*, float*, float*, float*, char*, char*, int*,
  int, int, int*, double*, int, int, int, int, int, double, long);
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts, float *x, float *y, float *z,
  char *oan, char *ofn, short *assignment, int arch, int ndt, int mesh_dims[3], double *goal,
  int gm, int lm, int rqi, int vmax, int ndims, double eigtol, long seed)
{
  int *a = malloc(sizeof(int)*(nvtxs > 0 ? nvtxs : 1));
  int r = chaco_int_iface(nvtxs, start, adjacency, vwgts, ewgts, x, y, z, oan, ofn, a, arch, ndt, mesh_dims, goal, gm, lm, rqi, vmax, ndims, eigtol, seed);
  for (int i = 0; i < nvtxs; i++) assignment[i] = (short)a[i];
  free(a);
  return r;
}
EOT
  rm -f "$C/lib/libchaco.so"
  ( cd "$CH" && gcc-11 -O2 -fPIC -shared -w -Imain -Iutil $(find . -name '*.c' ! -path './main/main.c') "$W/shortwrap.c" \
      -o "$C/lib/libchaco.so" -lm -Wl,--no-as-needed -L"$C/lib" -ltruchas-compat-hyinit -Wl,-rpath,"$C/lib" )
  # Petaca with the legacy parameter_list API (name(), positional default)
  tar -C "$W" -xzf "$SRCS"/petaca-*.tar.gz
  local PT; PT="$(echo "$W"/petaca-*)"
  sed -i -E 's/^(  (recursive )?subroutine get_[a-z_0-9]+\(this, name, value), stat, errmsg, default\)/\1, default, stat, errmsg)/' "$PT/src/parameter_list_type.F90"
  sed -i 's/^    procedure :: path$/    procedure :: path\n    procedure :: name => path\n    procedure :: set_name => set_path/' "$PT/src/parameter_list_type.F90"
  sed -i 's/  \$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>//' "$PT/CMakeLists.txt"
  cmake -S "$PT" -B "$PT/b" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DCMAKE_C_COMPILER=gcc-11 -DYAJL_ROOT="$TPL" -DCMAKE_PREFIX_PATH="$TPL" -DBUILD_TESTING=OFF >/dev/null
  cmake --build "$PT/b" --parallel "$(getconf _NPROCESSORS_ONLN)" >/dev/null
  rm -f "$C/lib/libpetaca.so"; cp "$PT/b/src/libpetaca.so" "$C/lib/"
  for f in "$PT"/b/src/mod_files/*.mod; do rm -f "$C/lib/$(basename "$f")"; cp "$f" "$C/lib/"; done
  rm -rf "$W"
  touch "$C/.compat-ok-v1"
}
# --- end compat builder ---

# Always build a private compat overlay (this tree predates the TPL stack in the image).
CTPL="$SCRATCH/tpl"
build_compat_tpl "$CTPL" > "$SCRATCH/compat.log" 2>&1 || { tail -n 40 "$SCRATCH/compat.log"; fail "could not build compat TPL overlay"; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="$CTPL"
export CCACHE_DISABLE=1

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -n 40 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -n -A5 "FAILED\|Error" "$SCRATCH/build.log" | head -n 60; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do [[ -f $c && -x $c ]] && EXE="$c"; done
[[ -n $EXE ]] || fail "truchas executable not found"

MPIFLAGS=(--oversubscribe)
[[ $(id -u) == 0 ]] && MPIFLAGS+=(--allow-run-as-root)
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1

GOLD_DIR="$SRC/test/ds11"
[[ -f $GOLD_DIR/ds11_golden/ds11.h5 ]] || fail "ds11 golden data missing"
RUN="$SCRATCH/run"; mkdir -p "$RUN"
cp "$GOLD_DIR"/*.g "$RUN"/
BASE="$GOLD_DIR/ds11.inp"
grep -qi "^ *nlk_preconditioner *= *'hypre_amg'" "$BASE" || fail "unexpected ds11.inp contents"

# Deck variants (case-insensitive edits of the stock ds11 deck)
sed -E "/^[[:space:]]*nlk_preconditioner[[:space:]]*=/Id" "$BASE" > "$RUN/vdef.inp"
sed -E "/^[[:space:]]*nlk_preconditioner[[:space:]]*=/Id; /^[[:space:]]*pc_amg_cycles[[:space:]]*=/Id" "$BASE" > "$RUN/vdef0.inp"
sed -E "s/'hypre_amg'/'Hypre_AMG'/I" "$BASE" > "$RUN/vamg.inp"
sed -E "s/'hypre_amg'/'bogus_pc'/I" "$BASE" > "$RUN/vbogus.inp"
grep -qi nlk_preconditioner "$RUN/vdef.inp" && fail "internal: variant edit failed"
grep -qi pc_amg_cycles "$RUN/vdef0.inp" && fail "internal: variant edit failed"

run_case() {
  local n="$1"
  ( cd "$RUN" && timeout 600 mpiexec "${MPIFLAGS[@]}" -n 4 "$EXE" -f -o:"$RUN/${n}_output" "$RUN/$n.inp" ) > "$RUN/$n.log" 2>&1
}

CMP="$SCRATCH/cmp.py"
cat > "$CMP" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import truchas
gold = truchas.TruchasData(sys.argv[2])
out = truchas.TruchasData(sys.argv[3])
nfail = 0
for sid in (2, 4):
    c, cg = out.cycle(sid), gold.cycle(sid)
    print("cycle series %d: %d (golden %d)" % (sid, c, cg))
    if c != cg: nfail += 1
r, rg = out.region(1, 2), gold.region(1, 2)
for sid in (3, 4):
    t, tg = out.field(sid, "Z_TEMP")[r], gold.field(sid, "Z_TEMP")[rg]
    e = abs((t - tg) / tg).max()
    v, vg = out.field(sid, "VOF")[:, 2], gold.field(sid, "VOF")[:, 2]
    ev = abs(v - vg).max()
    print("series %d: temp max rel err %.3e, vof max err %.3e" % (sid, e, ev))
    if not e <= 1e-6: nfail += 1
    if not ev <= 1e-6: nfail += 1
sys.exit(1 if nfail else 0)
PY

check_golden() {
  local n="$1" desc="$2"
  echo "== $desc"
  if ! run_case "$n"; then
    grep -v '^[[:space:]]*$' "$RUN/$n.log" | grep -i -m5 "fatal\|error" || true
    fail "$desc: Truchas run failed"
  fi
  local h5="$RUN/${n}_output/$n.h5"
  [[ -f $h5 ]] || fail "$desc: no output file"
  python3 "$CMP" "$TRUCHAS_BUILD_DIR/src/python" "$GOLD_DIR/ds11_golden/ds11.h5" "$h5" \
    || fail "$desc: results do not match HYPRE BoomerAMG reference"
}

check_golden vdef  "ds11 with NLK_PRECONDITIONER omitted"
check_golden vdef0 "ds11 with NLK_PRECONDITIONER and PC_AMG_CYCLES omitted"
check_golden vamg  "ds11 with explicit NLK_PRECONDITIONER='Hypre_AMG'"

echo "== ds11 with unknown NLK_PRECONDITIONER value"
if run_case vbogus; then fail "unknown NLK_PRECONDITIONER value was accepted"; fi
grep -qi "nlk_preconditioner" "$RUN/vbogus.log" || fail "unknown NLK_PRECONDITIONER: no error message naming the keyword"

echo "== existing regression tests ds1 (SSOR) and ds11 (HYPRE_AMG)"
LIST="$(/opt/truchas-tools/test-truchas.sh -R '^(ds1|ds11)$' -N 2>&1 || true)"
echo "$LIST" | grep -q "Total Tests: 2" || { echo "$LIST"; fail "expected tests ds1/ds11 not registered"; }
TEST_JOBS=2 /opt/truchas-tools/test-truchas.sh -R '^(ds1|ds11)$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -n 40 "$SCRATCH/ctest.log"; fail "ds1/ds11 regression tests failed"; }

echo "All checks passed"
echo PASS
