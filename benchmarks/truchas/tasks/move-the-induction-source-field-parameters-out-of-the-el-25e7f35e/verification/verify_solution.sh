#!/bin/bash
# Hidden verifier: INDUCTION_SOURCE_FIELD namelist.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }
ok() { echo "ok: $*"; }

# Locate the Truchas source root inside the workspace.
if [[ -f $SRC/CMakeLists.txt && -d $SRC/src/truchas ]]; then ROOT=$SRC
elif [[ -f $SRC/truchas/CMakeLists.txt && -d $SRC/truchas/src/truchas ]]; then ROOT=$SRC/truchas
else fail "cannot locate Truchas source tree under $SRC"; fi

T=$SCRATCH/src
mkdir -p "$T"
tar -C "$ROOT" --exclude=.git -cf - . | tar -C "$T" -xf - || fail "copy failed"

# Reference data and meshes must be untouched.
( cd "$T/test" && md5sum -c --quiet ) <<'MD5' || fail "EM reference data or meshes were modified"
685364477439b8d647f8e52aaff4f1cf  em1/em-qcyl-hex-void.gen
233c5afbaf5b046ded8899d1aea77a14  em1/em-qcyl-tet.gen
8d558ba04d560c32b82a3d7a2410734d  em2/em-qcyl-hex.gen
233c5afbaf5b046ded8899d1aea77a14  em2/em-qcyl-tet.gen
fec89284555ac934d24c20de9355630b  em3/em-oball-hex.gen
fa44975ea1e7ad753d6a32e163b9f694  em3/em-oball-tet.gen
ef86b6b293f9e5fdd1a3a39f9a9180b2  em1/em1_golden/em1.h5
54f5c07949b82ac14a60443c818e7b8a  em2/em2_golden/em2.h5
a2602f603ba9f1cacfa6b52a171a5e83  em3/em3_golden/em3.h5
MD5

# Install the hidden canonical em1/em2/em3 decks (new syntax) and drivers.
base64 -d > "$SCRATCH/decks.tgz" <<'B64'
H4sIAAAAAAAAA+1bW1PbShLOs37FEKoOJisbS76lUsUDAefgUxgo25zdbCqlkqWxPefoFo1EcH79ds/oZnwnAbO7nhcjTU9Pd0/f
PklQVzuhrlZhXvDmuUYVRrNZx1+t1agWf3E0qpr+RmvoLa3erNd1oNO0er3xhlSfTaLCiHlkhoS8GYf+t1V06+b/S4d2Qc7+1el/
7nbbg17nnHSuL+7OB52ba3LZPht0rn8n/+wMLsmg022XL9q37euL9vWAtLukf3PXO28ryvnUYZ4dMst0iOV7dmxFfkiYR0wSe2zk
h65KTCeioWdGzBsT1xx7NGIWGTHq2BVCLnzXBHLGFd+j5FtshkBM/BEwiCYwYYU+52VOrYj5HmzCHXOoEh6HoR97NrXJcEq471Iy
Cikt88C0aEUZTCgKmQjE7lk0hR2IY4ZjmkgHHEZAC/emcr8I1lhCG7iOJibI5Cks4sAlpCAo8uR+HMIaa2KGFojJOGjCSQmVYlFs
UxWl+BZTz5oeI5U3hjX0noamo0TMpZzYcYhmEJsBM07TrTlzY8dEJZO9JvSBwIoJiGE5wJsLMtRSEVqSkI5z6ohGkhp0RqsDtS8W
pGxUMqS4sz+MwN7CbgqPhzYYhwObVAwkt6jj8Iqi/NZt9y8VIpYbI+ZQckqOqFv+BmYqA2H53md2ZUy9IyCyfD+0GZwyNTg4AzXA
uugKp6RaqWrKCbBrd41VHEGFGWZL+dxefu53zvvIx8RTMB2OfDL3047UwpWOV3/edC6Q8YSakRGFpscDP4xgVSUKY3AYQqgDLhb6
qX/yfA63vOh8+nTXh7gw+jdXf7Z7sMAcciOibmBEvkPkEDLCVEid+alGpUrLtWQh9cDDnGCaUBQXzk1lCz3nbyMIKWrG0FEoWuVo
MoV7humOUb/Awr8Ma2o54DDJznqyFhmKncCOhODhCSnBO6M4xKOoVVEM1PfmbnB7N0AT38RREEfGQK5UiVaVoib3LyIpoVh1fddt
9+TJ2JEBckJy9YoE7av2+aB30z37/bo9kIQ8ogE3QAgpNBBrurxt2lMDGIBDZYJr4swfDBmHqZqnpI4+M07oNLTXe3kHiVkkDAWC
wz1fiu1AUDrCNChWlvUMmdaMT5321QVQy5gFsgaq3hAGaDWE/lmg4/Q7YF6tqPBHA35hNsl9IH9IvXE0QSJJUpc/gpX4G4UKGZy6
CH480R9Hi4xlfDxXiGe6ImYe1OnpaRVOPJoG4kZALbjCjGZwGhnM5pl2q/iYQeAwSAaXMh8XGLJJeZLee8RWROGB93CJh4J5FROH
h04E+fnjOTE9G+8yV/KGBG37mHo8HzP6WDlYJNJBJtOPU+E5JHBMj/IjmJmXiRyQHjUdZ0q+o4elsvCp69IonJIsRmD1I+lrygGI
fw5JPcv6SZkAEdMCoPz28ebiMxxNX5YJ4zoRbgQpQiZaTF8Ycl3MZd0kERnXsTuU7oa+mt9OlhdyFEwPFkcfhBawmC1MzyKivlJE
fYWIn6AMkWIZyqSZ45em3lTM9JiHpvX3WBTxFfv8Nrhs97pnV8JpMw/5PvEhUwxxrQmHzTyOpZMKRqmvjJz4Aa/nfBduwVSScnGL
7tkAstbZVWGD2WOyqcexgxAxLIKfQ7ixEbMMrCfItSHvzzQcuIOWVRbskIxH85jZ62tl0J9VBsyWDZBh153ofuxiUFcH/KfvFv9V
a/P4r7XHfy8xNsV/7e5tu3c2uOs9goG3Z70zWNru9V85FITi4lJzyBzMetigzKRBM0QElVcgmwYUOHrRIyym2D70g9DHpKAMWE3F
dmRLTKYk0K5Y3f1wAUgjPwnSXiE+2zEQE/ig/gQgli18KhBL1xaB2MuiLTgQ6ADEgwkjmoRwzL5ji82aW2Kxl4ZiRbzVSKyyCGVV
arS+h1T/j5BqEYzQXhWiWiHhrwc6qnjuswXWeT6YYYxiz8K9OBu75pHIHDK7GzzmFg0iJitzRgjzZZySYfvp7lrkhILUGacsWn1n
6vku2F2kX7gCEegIJMdEwJPcrjdoHR++tBoykws6+hBADgeikqZ+OEY6VWbsjCKko3sz5DPIdIFQudTbyaVhqi/XMVnqKmmKMpPe
aKp5Fl0sLcnkxUMXQ09v1NZrsusWdD92OKhbA/xX2yX+q+t6Yw7/NZp7/PcSQ1+L/wbt/oDc9m4+XrW7UEhDNmZe2YL8Q0NsRKBh
KCKwAhQSwO9H2XxgiAcL2NAWMK+i9NPOAhobSGqOD92haG2wV2FQjwUS8qAhwXod+FCY2D10GBa2uQgXQ7j0cIHpKQVgqWa7ziJM
EoQ+lCS5h0n0MtRgfMknyhS0iZbPnIpymb52Wwr1ykugHvZoKVCEpcxTUG5hIcSXyCoBgiDkCuTm45JfBt0kt42x23ZQRMuq4XNi
vlmgwzwW5W+D4AaE5vcC6nk1CDHnmO/Y2AQ9vuybMq26DT5bhHxyCHVawAsCa8x0QgJPLUQ+q9lOn8BWSAsY5lSgKbOApdTlKOph
tRw/VspRQFIApcJ5KDUvZG297vNociGcfMwZ2sfG9nh6MWjOWZzfdARyiF3D8f2Apy+XZTnAq9q7JDpMm8VcOr3wUkcC9PyGBUWD
ekkSqYpAH8zCMkxclV+AybaGZElO688cNV8C0WYdgj/pFVSiWwpNUfElu6X1FsmLW6G9xbktDAVIsC7jPMdqeMt0h3jaIvvNAJvd
YMT9q6hdDOpqJxHlUburVYLp8+yBTX6r1Vj6/qfebD3q/3WtVt33/y8xDg9OYh6eDJl3Qr17Ekyjie/VFAVKJLZo0INZE5Mrik1H
JIw9A32lFAHp8QcFmxpvZDInKW7YitjQNKhJ5wC3kbKSMClBTXqbfGv69ljQj30HkklKJ1eVkMYI5JT4NnXSAHJBnxcHQ3bfsFSu
qsjrkqZBo6on5IcEe0UEAn/5sUNF/ynlZLbIw+ICVcr5iIJaAgIQ9g9cZdy+Pf4yt/HXTH5YKmXdbqk03D9OUxNXLN8NACaINgx6
yxKKpQrWoBEtvwemuRZvUxtX8Asl3PM40zlp9TRSJg3CJ7AGOh2AY/g6S+Cv5CXUEtskOuH24hrwimSJgC7EFwclTW0mx58bMxGH
Q5mlHApPSaw5zqhQzpwskzqff/oprDPnjCmrG9vxkAiMZD820OEyjZvHyXxiwjp5l5vx8Gc0PNzaXbTGFnomHtMCj9G0VS4j/aA5
b5HHTnO4yG1aKkTmh2R+M885/FnfOHw+7/hBQ3/eEovCRVO15qtVvLqd1iPmzeeMpSGhZTHxU6r8RJ7dPnQ2z7R5rm2V9er6wNGe
GjlaS9W1V+tB24dO4SnhfADBnCHmltb46vFyU1Wf01Jzsj0t1goPEbcLu8InKmvD6t8GfrSzLqpGi8Nq/eItomqUhRXKv1zPlFNI
sfc0eOy6ZjgtiZ3kSYVUPLIVdxRoUkfEEJ+TGsbp6VvDwMfKhvH2Q9LWQT+bizeQv23vnoW+5+KnPdDTmrETlY5nOtnZLldMmRz8
JkopsNndddv+ywZ+/yfxn74r/KdX6/U5/Kft3/+8yHh5/KdvgP90I4N/egH+HZLBBCvHH1nSJFBjreTfprhKYo6voPxQ/qeU7zj+
d/l9B5YI/NY84BW5Mf4N+37JAY2aFJCmqr3PLrT3qq4ff1UyJDTGSiNWPwZA4y/VhG7DapLRbtDdbIRz5poZffNmJtUPdUENv2gf
vuYaphppm6q0UT0EqJ6VxQ1bh8VlUB6Arq2B82lRWwPdZ8ie0jwWxNsXu/141QO//5D1v7ar+q/VGtpc/df3z39fZLx8/a9tUP9r
ef2vzdT/R2hxUa7X5grSolQ/T7Vtpq+vKlraZiVrDpXWEmi72yLW2Bex/diP/diP/diP/diP/diP/diP/7XxH+Wj2KcAUAAA
B64
tar -C "$T/test" -xzf "$SCRATCH/decks.tgz" || fail "deck extraction failed"

# Build-compatibility shim for the newer TPLs in this image (Petaca 25.06,
# Hypre 2.31); unrelated to the task.
for f in $(grep -rlE '\b(params|plist)%(name\(\)|set_name\()' --include='*.F90' "$T/src" || true); do
  sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g; s/\b(params|plist)%set_name\(/\1%set_path(/g' "$f"
done
f=$T/src/truchas/flow/algebraic_turb_model_type.F90
[[ -f $f ]] && sed -i -E "s/call params%get\('(cmu|ke fraction)', *(this%[a-z_]+), *([0-9.]+_r8)\)/call params%get('\1', \2, default=\3)/" "$f"
f=$T/src/truchas/solver/hypre_ext.c
if [[ -f $f ]] && ! grep -q HYPRE_Initialize "$f"; then
  sed -i -E 's/^([[:space:]]*ierr = HYPRE_IJ(Matrix|Vector)Create\()/  if (!HYPRE_Initialized()) HYPRE_Initialize();\n\1/' "$f"
fi

# Ensure a Chaco library is findable (the TPL prefix may lack it).
if ! ls "${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"/lib/libchaco.* >/dev/null 2>&1; then
  CD=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d $CD ]] || fail "no Chaco library or sources available"
  mkdir -p "$SCRATCH/chaco/obj" "$SCRATCH/chaco/lib"; i=0
  while IFS= read -r c; do i=$((i+1)); gcc -O2 -fPIC -w -I"$CD/main" -I"$CD/util" -c "$c" -o "$SCRATCH/chaco/obj/o$i.o" || fail "chaco build"; done < <(find "$CD" -name '*.c' ! -path '*/main/main.c' | sort)
  gcc -shared -o "$SCRATCH/chaco/lib/libchaco.so" "$SCRATCH"/chaco/obj/*.o -lm || fail "chaco link"
  export CHACO_ROOT=$SCRATCH/chaco
fi

export TRUCHAS_SOURCE_DIR=$T TRUCHAS_BUILD_DIR=$SCRATCH/build TRUCHAS_INSTALL_DIR=$SCRATCH/install
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -n 30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 || { grep -A8 -E 'FAILED|Error' "$SCRATCH/build.log" | head -n 60; fail "build failed"; }
ok "build"

# 1. Regression tests em1, em2, em3 with the new-syntax decks.
n=$(/opt/truchas-tools/test-truchas.sh -R '^em[123]$' -N 2>/dev/null | grep -c 'Test *#')
[[ $n -eq 3 ]] || fail "expected 3 em tests registered, found $n"
TEST_JOBS=3 /opt/truchas-tools/test-truchas.sh -R '^em[123]$' > "$SCRATCH/ctest.log" 2>&1 || { tail -n 60 "$SCRATCH/ctest.log"; fail "em1/em2/em3 regression tests"; }
grep -q '100% tests passed, 0 tests failed out of 3' "$SCRATCH/ctest.log" || fail "em regression summary"
ok "em1 em2 em3 regression tests"

# 2. Behavioural probes on variants of the em2 deck.
EXE=$(ls "$SCRATCH"/build/src/truchas/t-* 2>/dev/null | head -n 1)
[[ -x $EXE ]] || fail "truchas executable not found"
P=$SCRATCH/probe; mkdir -p "$P"; cp "$T"/test/em2/*.gen "$P/"
BASE=$T/test/em2/em2.inp
mk() { # name, replacement source-field block ('|' = newline), extra ELECTROMAGNETICS lines
  python3 - "$BASE" "$P/$1.inp" "$2" "${3:-}" <<'PY'
import sys,re
base,out,blk,extra=sys.argv[1:5]
s=open(base).read()
m=re.search(r'&INDUCTION_SOURCE_FIELD.*?\n/[ \t]*\n',s,re.S|re.I)
s=s[:m.start()]+(blk.replace('|','\n')+'\n' if blk else '')+s[m.end():]
if extra:
    s=re.sub(r'(?im)^&ELECTROMAGNETICS[ \t]*$', lambda mm: mm.group(0)+'\n'+extra.replace('|','\n'), s, count=1)
open(out,'w').write(s)
PY
}
run() { ( cd "$P" && rm -rf "out_$1" && timeout 600 mpiexec -n 1 "$EXE" -o:"out_$1" "$1.inp" > "$1.log" 2>&1 ); }
expect_ok() { mk "$@"; run "$1" || { tail -n 15 "$P/$1.log"; fail "probe $1 should run successfully"; }; ok "accepts $1"; }
expect_reject() {
  mk "$@"; if run "$1"; then fail "probe $1 should be rejected as an input error"; fi
  grep -q 'Source cycle' "$P/$1.log" && fail "probe $1 was not rejected before the EM solve"
  ok "rejects $1"
}
joule_cmp() { # a b mode
  python3 - "$P/out_$1/$1.h5" "$P/out_$2/$2.h5" "$3" <<'PY'
import sys,h5py,numpy as np
def J(f):
    with h5py.File(f,'r') as h: return np.array(h['Simulations/EM001/Non-series Data/JOULE'])
a=J(sys.argv[1]); b=J(sys.argv[2]); mode=sys.argv[3]
d=np.abs(a-b).max()/max(np.abs(b).max(),1e-300)
print('rel diff',d)
sys.exit(0 if (d<1e-8 if mode=='same' else d>0.5) else 1)
PY
}

blk="&INDUCTION_SOURCE_FIELD|  frequency = 500.0|  uniform_strength = 2.3e4"
expect_ok base "$blk|  orientation = 'z'|/"
expect_ok upper "$blk|  orientation = 'Z'|/"
joule_cmp upper base same || fail "orientation 'Z' should equal 'z'"
expect_ok dflt "$blk|/"
joule_cmp dflt base same || fail "default orientation should be z"
expect_ok ox "$blk|  orientation = 'x'|/"
joule_cmp ox base differ || fail "orientation 'x' should change the applied field direction"
expect_ok nouni "&INDUCTION_SOURCE_FIELD|  frequency = 500.0|/"
python3 - "$P/out_nouni/nouni.h5" <<'PY' || fail "omitted uniform_strength should default to 0 (zero Joule heat)"
import sys,h5py,numpy as np
with h5py.File(sys.argv[1],'r') as h: a=np.array(h['Simulations/EM001/Non-series Data/JOULE'])
sys.exit(0 if np.abs(a).max()==0.0 else 1)
PY
ok "uniform_strength default 0"
expect_ok tdep "&INDUCTION_SOURCE_FIELD|  times = 10.0, 20.0|  frequency = 500.0, 1000.0, 500.0|  uniform_strength = 2.3e4, 1.0e4, 2.0e4|/"
expect_ok legacy "$blk|  orientation = 'z'|/" "  use_legacy_bc = .true.|  em_domain_type = 'quarter_cylinder'|  symmetry_axis = 'z'"
joule_cmp legacy base same || fail "legacy BC run should reproduce the base Joule heat"

expect_reject missing ""
expect_reject nofreq "&INDUCTION_SOURCE_FIELD|  uniform_strength = 2.3e4|/"
expect_reject zerofreq "&INDUCTION_SOURCE_FIELD|  frequency = 0.0|  uniform_strength = 2.3e4|/"
expect_reject negfreq "&INDUCTION_SOURCE_FIELD|  times = 10.0, 20.0|  frequency = 500.0, -500.0, 500.0|/"
expect_reject badorient "$blk|  orientation = 'q'|/"
expect_reject nonincr "&INDUCTION_SOURCE_FIELD|  times = 20.0, 10.0|  frequency = 3*500.0|  uniform_strength = 3*2.3e4|/"
expect_reject equaltimes "&INDUCTION_SOURCE_FIELD|  times = 10.0, 10.0|  frequency = 3*500.0|/"
expect_reject freqcount "&INDUCTION_SOURCE_FIELD|  times = 10.0, 20.0|  frequency = 2*500.0|  uniform_strength = 3*2.3e4|/"
expect_reject unifcount "&INDUCTION_SOURCE_FIELD|  times = 10.0, 20.0|  frequency = 3*500.0|  uniform_strength = 2*2.3e4|/"
expect_reject unifcount1 "&INDUCTION_SOURCE_FIELD|  frequency = 500.0|  uniform_strength = 2.3e4, 1.0e4|/"
expect_reject old_freq "$blk|/" "  source_frequency = 500.0"
expect_reject old_unif "$blk|/" "  uniform_source = 2.3e4"
expect_reject old_times "$blk|/" "  source_times = 10.0, 20.0"

echo PASS
exit 0
