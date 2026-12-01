#!/bin/bash
# Hidden verifier: CUTVOF moved from NUMERICS to DIFFUSION_SOLVER; cutoffs_module removed.
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f $WS/CMakeLists.txt && -d $WS/src/truchas ]]; then
  SRC0=$WS
elif [[ -f $WS/truchas/CMakeLists.txt && -d $WS/truchas/src/truchas ]]; then
  SRC0=$WS/truchas
else
  fail "cannot locate Truchas source tree under $WS"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

# ---------------------------------------------------------------- source copy
SRC=$SCRATCH/src
mkdir -p "$SRC"
tar -C "$SRC0" --exclude=.git -cf - . | tar -C "$SRC" -xf - || fail "copying source failed"

# ---------------------------------------------------------- requirement: module gone
if grep -rliE '^[[:space:]]*module[[:space:]]+cutoffs_module\b' "$SRC/src" >/dev/null 2>&1; then
  fail "cutoffs_module is still defined in the source tree"
fi

# -------------------------------------- environment compatibility shims (unrelated)
# The container's TPLs (petaca, hypre) are newer than this Truchas snapshot.
while IFS= read -r f; do
  sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g; s/\bparams%set_name\(/params%set_path(/g' "$f"
done < <(grep -rlE '(params|plist)%name\(\)|params%set_name\(' "$SRC/src" --include='*.F90' 2>/dev/null || true)
ATM=$SRC/src/truchas/flow/algebraic_turb_model_type.F90
[[ -f $ATM ]] && sed -i -E "s/(call params%get\('[^']*', this%[a-z_]+, )([0-9])/\1default=\2/" "$ATM"
HEXT=$SRC/src/truchas/solver/hypre_ext.c
if [[ -f $HEXT ]] && ! grep -q 'HYPRE_Initialize' "$HEXT"; then
  python3 - "$HEXT" <<'EOF'
import sys,re
p=sys.argv[1]; s=open(p).read()
s=re.sub(r'(\n\s*ierr = HYPRE_IJ(Matrix|Vector)Create\()', r'\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\1', s)
open(p,'w').write(s)
EOF
fi

# ------------------------------------------------------------------ chaco
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
if ! ls "$TPL"/lib/libchaco.* "$TPL"/lib64/libchaco.* >/dev/null 2>&1; then
  CSRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  if [[ ! -f $CSRC/main/chaco.h ]]; then
    CSRC=$(find / -path /proc -prune -o -type f -path '*libraries/chaco/main/chaco.h' -print 2>/dev/null | head -n1)
    CSRC=$(dirname "$(dirname "$CSRC")")
  fi
  [[ -f $CSRC/main/chaco.h ]] || fail "no libchaco and no chaco sources"
  mkdir -p "$SCRATCH/chaco/obj" "$SCRATCH/chaco/lib"
  CC=gcc-11; command -v $CC >/dev/null || CC=gcc
  i=0
  while IFS= read -r f; do
    i=$((i+1))
    $CC -O2 -fPIC -w -I"$CSRC/main" -I"$CSRC/util" -c "$f" -o "$SCRATCH/chaco/obj/o$i.o" || fail "chaco compile failed"
  done < <(find "$CSRC" -name '*.c' ! -path '*/main/main.c' | sort)
  ar rcs "$SCRATCH/chaco/lib/libchaco.a" "$SCRATCH"/chaco/obj/*.o
  export CHACO_ROOT=$SCRATCH/chaco
fi

# ------------------------------------------------------------------ build
export TRUCHAS_SOURCE_DIR=$SRC
export TRUCHAS_BUILD_DIR=$SCRATCH/build
export TRUCHAS_INSTALL_DIR=$SCRATCH/install
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -n 30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1 || { grep -E -A5 'Error|FAILED' "$SCRATCH/build.log" | head -n 40; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && EXE=$c && break
done
[[ -n $EXE ]] || fail "truchas executable not found"

# ------------------------------------------------------------------ decks
TDIR=$SRC/test/sloshing-flow
[[ -f $TDIR/sloshing-flow.inp && -f $TDIR/disk+mold.g ]] || fail "sloshing-flow test inputs missing"
GOLD=$TDIR/sloshing-flow_golden/sloshing-flow.h5
[[ -f $GOLD ]] || fail "sloshing-flow golden output missing"

RUN=$SCRATCH/run
mkdir -p "$RUN"
cp "$TDIR/disk+mold.g" "$RUN/"
cp "$TDIR/sloshing-flow.inp" "$RUN/tree.inp"

# Base deck: tree deck with every cutvof assignment removed.
python3 - "$TDIR/sloshing-flow.inp" "$RUN" <<'EOF'
import sys,re,os
src,run=sys.argv[1],sys.argv[2]
lines=open(src).read().splitlines()
base=[l for l in lines if not re.match(r'\s*cutvof\s*=', l, re.I)]
def insert(nml, extra):
    out=[]; inside=False; done=False
    for l in base:
        if re.match(r'\s*&'+nml+r'\b', l, re.I):
            inside=True; out.append(l); continue
        if inside and not done and re.match(r'\s*/\s*$', l):
            out.append('  '+extra); done=True; inside=False
        out.append(l)
    assert done, nml
    return '\n'.join(out)+'\n'
open(os.path.join(run,'default.inp'),'w').write('\n'.join(base)+'\n')
open(os.path.join(run,'explicit.inp'),'w').write(insert('DIFFUSION_SOLVER','cutvof = 1.0e-8'))
open(os.path.join(run,'large.inp'),'w').write(insert('DIFFUSION_SOLVER','cutvof = 0.3'))
open(os.path.join(run,'negative.inp'),'w').write(insert('DIFFUSION_SOLVER','cutvof = -0.1'))
open(os.path.join(run,'numerics.inp'),'w').write(insert('NUMERICS','cutvof = 1.0e-8'))
EOF
[[ $? -eq 0 ]] || fail "deck generation failed"

MPIEXEC=$(command -v mpiexec || command -v mpirun || true)
run_deck() {
  local name=$1
  rm -rf "$RUN/out_$name"
  ( cd "$RUN" && timeout 600 ${MPIEXEC:+$MPIEXEC -n 1} "$EXE" -o:"out_$name" "$name.inp" ) > "$RUN/$name.stdout" 2>&1
}

for d in explicit default large tree; do
  run_deck $d || { tail -n 25 "$RUN/$d.stdout"; fail "deck '$d' did not run successfully"; }
  [[ -f $RUN/out_$d/$d.h5 ]] || fail "deck '$d' produced no output"
done

if run_deck numerics; then
  fail "CUTVOF in the NUMERICS namelist was accepted; it must be rejected"
fi
if run_deck negative; then
  fail "negative DIFFUSION_SOLVER CUTVOF was accepted; it must be a fatal input error"
fi

# ------------------------------------------------------------------ compare
python3 - "$RUN" "$GOLD" <<'EOF' || fail "result comparison failed"
import sys, h5py, numpy as np
run, gold = sys.argv[1], sys.argv[2]
def get(path, sid=2):
    f = h5py.File(path, 'r')
    g = f['Simulations/MAIN/Series Data/Series %d' % sid]
    o = np.argsort(f['Simulations/MAIN/Non-series Data/CELLMAP'][:])
    return int(g.attrs['cycle']), g['Z_TEMP'][:][o], g['VOF'][:][o][:, 0]
G = get(gold)
R = {n: get(f'{run}/out_{n}/{n}.h5') for n in ['explicit', 'default', 'large', 'tree']}
bad = 0
for n in ['explicit', 'default', 'tree']:
    c, t, v = R[n]
    et = np.max(np.abs(t - G[1]) / np.abs(G[1])); ev = np.max(np.abs(v - G[2]))
    ok = c == G[0] and et <= 1e-10 and ev <= 1e-8
    print(f"{n}: cycle {c} (gold {G[0]}), temp max rel err {et:.3e}, vof max err {ev:.3e} -> {'ok' if ok else 'BAD'}")
    bad += not ok
c, t, v = R['large']
d = np.max(np.abs(t - R['explicit'][1]) / np.abs(R['explicit'][1]))
ok = d > 1e-3
print(f"large cutvof: temp max rel diff vs 1e-8 run {d:.3e} -> {'ok' if ok else 'BAD (cutvof value not used)'}")
bad += not ok
sys.exit(1 if bad else 0)
EOF

echo PASS
