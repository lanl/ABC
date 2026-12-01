#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Work on a private copy of the tree so environment-compatibility shims
# (unrelated to the task) can be applied without touching the solver's tree.
mkdir -p "$SCRATCH/src"
tar -C "$SRC" --exclude=./.git -cf - . | tar -C "$SCRATCH/src" -xf -
T="$SCRATCH/src"
grep -rlE '\b(params|plist)%name\(\)' "$T/src" 2>/dev/null | while read -r f; do
  sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g' "$f"
done || true
f=$T/src/tools/RadE/patching/re_patch_type.F90
[[ -f $f ]] && sed -i "s/params%set_name('patches')/params%set_path('patches')/" "$f"
f=$T/src/truchas/flow/algebraic_turb_model_type.F90
[[ -f $f ]] && sed -i -E "s/params%get\('cmu', this%cmu, 0.05_r8\)/params%get('cmu', this%cmu, default=0.05_r8)/; s/params%get\('ke fraction', this%ke_fraction, 0.1_r8\)/params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" "$f"
f=$T/src/truchas/solver/hypre_ext.c
if [[ -f $f ]] && ! grep -q HYPRE_Initialize "$f"; then
  sed -i -E 's/^(  ierr = HYPRE_IJ(Matrix|Vector)Create\(MPI_COMM_WORLD)/  if (!HYPRE_Initialized()) HYPRE_Initialize();\n\1/' "$f"
fi

# Chaco fallback if the TPL prefix lacks it.
if [[ ! -f ${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}/lib/libchaco.so && -z ${CHACO_ROOT:-} ]]; then
  CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  if [[ -d $CHACO_SRC ]]; then
    mkdir -p "$SCRATCH/chaco/lib"
    (
      cd "$CHACO_SRC"
      srcs=()
      for d in assign bpmatch coarsen connect eigen graph inertial input internal klspiff \
               klvspiff main misc optimize refine_map refine_part submain symmlq tinvit util; do
        for g in $(tr '\n\t' '  ' < "$d/CMakeLists.txt" | sed 's/add_sources(chaco//; s/)//'); do
          srcs+=("$d/$g")
        done
      done
      gcc-11 -O2 -fPIC -shared -w -Imain -Iutil "${srcs[@]}" -o "$SCRATCH/chaco/lib/libchaco.so" -lm
    ) || fail "could not build chaco"
    export CHACO_ROOT="$SCRATCH/chaco"
  fi
fi

export TRUCHAS_SOURCE_DIR="$T"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -n 30 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A8 -E "Error|FAILED" "$SCRATCH/build.log" | head -n 60; fail "build failed"; }

EXE=$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -n 1 || true)
[[ -n $EXE && -x $EXE ]] || fail "truchas executable not found"

echo "== existing regression test diffusion-mtc"
n=$(/opt/truchas-tools/test-truchas.sh -R '^diffusion-mtc$' -N 2>/dev/null | grep -c 'diffusion-mtc' || true)
[[ $n -ge 1 ]] || fail "diffusion-mtc test not registered"
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R '^diffusion-mtc$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -n 40 "$SCRATCH/ctest.log"; fail "diffusion-mtc regression test failed"; }

echo "== MTC temperature-dependence checks"
cat > "$SCRATCH/check.py" <<'PYEOF'
MESH_B64 = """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
blOLHtAnQ7skQ72ToXw16DH9mEn6CSEfb9PF/Mx+H+NPCOlifpgOuCQD/yVvF8KYvk0IV5nQ1TUd2sfUh34puUjwC730i2p5H/gk
Gfi/Rrg23y6Ek4R87Cb5ow/8mszthGeSod9R4xvaB7mB9ng3eSv4GL9N8Ku89LfU8h6mg/wCPm8CLuZh9O1Culk+tb0P/QiU6yjU
/6gav02Ir/LSF983S4d+7T/tnXtwVdUVxnMlCaCptbwjRBQoRUFBHimIMYQQHoICY7V1xpk+xvGPTqdD7ZTaYrW1dkofozTmcXPv
zQOUVkdrq1Yp6KiI+ChVq6gV0dEWpSo6VrFUwWrXnvs7ePIlZ/ZNlEk77Dvzzcq5Z629z/72Ofvsldnfvny/kXo2Hvye8Z7n6CO/
jJzX43TC+Yycz/Oz5Z7I5p//G+7pwE6X82k5H32fkeOsHLfJcavHPy3HOU99Wt41ctzuKc9Xv9bX5PFv5Hht3lbDV/W1cpwT25rg
d534ZcSm5Tjr8W9OiOf6u9ipCd/3tdX7M5twf2r/Nnvun5ynv339X5/gv076NeJ/nfRXVvqpVb5Py/lD3E9dnoOePh++56un/DYl
1N+awG9bwnMR+bfL+UKfi0+a3+YEfpUHHz8tnv7JdC7nYHtb5LhReNBx5lC1v9nTnlxnng72Z1r6saf1X5PAb4vnftPxtb2X9Sf1
b1L/ab16X/e0/qYC76+If32e2uS4p/W3JNz/Oh5H43ubPO+tH7P/GwrkP3pftEu9HcJDb/lvLpD/poT7P9PL+jMFtn+tvM/WJvTD
xx0fMgnvvaaE8jOe9vvON3vG/bTn/k574vV+TYpPur4mT/0Zz/2XTbg+LU/PZzz+eqzzEu2vVk+8xun1ZD3l5zzXn/bEZz3XK/OD
Ls+tWh1XGmSc0/PphPPR+Fgv5TdKfL3E67ie8Xyf9lz3Gqk3K/FqdV7TmFB/2jP/CfbQWO2XpPMN3b8Xusw7Wgoc/5s8eXubZzws
MC9IfF9o3NXd5y2J9Td0/57WcTDxvNb/q4Trbymw/Znux63E8/r/ioR5hu992qW/ZBz2tr85Yd7R6qk/m3C9Sdfnq785obxcge1v
9bQ/6+n/NQn+Sfdvi6d92e6fjy71Z3rZ/777P1fg/RfVn+th/b7yfee7X7m8jCXBkS105fK2P+X955T03crlSb1auTz5he2/7G7l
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
G2ywwQYbbLDBBhtssMEGG+zhbv8LlrKH0ysEAQA=
"""
GOLD_D = [float(v) for v in """1.124243892654494 1.1576954990941413 1.1939024197153156 1.2327586284991714 1.2741869398670966 1.3181132146983596 1.3644494440100081 1.4130748418703845 1.4638027035376078 1.516311263086194 1.1237934569942318 1.1574940992675637 1.1938157276180645 1.2327288533139953 1.274194220950632 1.3181623473214201 1.364573034452141 1.4133549627042175 1.464425452155177 1.517690558026747 1.1233478464107227 1.1572943921523413 1.1937296245662934 1.2326992696311503 1.2742015256957968 1.318211364432057 1.3646962321795386 1.413633943748374 1.4650449493850222 1.5190605970968083 1.1242438925105198 1.1576954989415962 1.1939024195515442 1.232758628327003 1.2741869396925694 1.31811321451012 1.3644494437899881 1.4130748416322017 1.4638027032989716 1.5163112628605036 1.1237934568583947 1.1574940991223435 1.1938157274625352 1.2327288531530356 1.2741942207910815 1.318162347148432 1.3645730342452411 1.413354962478217 1.4644254519275517 1.5176905578130298 1.1233478462765119 1.1572943920099479 1.1937296244156679 1.2326992694794294 1.2742015255524326 1.3182113642751159 1.3646962319829277 1.413633943527059 1.4650449491592872 1.5190605968843556 1.124243892238334 1.1576954986066115 1.1939024191646697 1.2327586279039076 1.2741869392411684 1.3181132139980043 1.3644494432226297 1.4130748410586715 1.4638027027355618 1.5163112623645658 1.1237934566019212 1.1574940988076687 1.1938157271021856 1.2327288527596454 1.2741942203754557 1.3181623466748622 1.3645730337189335 1.413354961939608 1.4644254513988402 1.5176905573434554 1.1233478460239843 1.1572943916983505 1.1937296240609423 1.232699269095348 1.2742015251542682 1.3182113638134132 1.364696231464792 1.4136339429953524 1.4650449486379147 1.519060596422006 0.763757468055392 0.763757468548801 0.7637574690171062 0.7637579814311924 0.7637579818995988 0.7637579823106534 0.7637584944078107 0.7637584949229342 0.7637584953406111 0.7668658790336936 0.7668658795135687 0.7668658799675101 0.766866733838089 0.7668667342933183 0.7668667346897141 0.7668675876106065 0.7668675881066501 0.7668675885028153 0.7730827744438348 0.7730827749278566 0.7730827753858776 0.7730845392508274 0.773084539709019 0.773084540107811 0.7730863010034678 0.7730863015029654 0.7730863019005552 0.7824080456603959 0.7824080461292577 0.7824080465646897 0.7824118945355555 0.7824118949786488 0.7824118953549304 0.7824157344799161 0.7824157349593008 0.7824157353282815 0.7948407940249372 0.794840794504521 0.7948407949321079 0.794849287920911 0.7948492883728833 0.7948492887402396 0.794857756161252 0.7948577566499254 0.7948577570076978 0.8103781014844725 0.810378101928115 0.8103781023369396 0.8103968935686732 0.8103968939902652 0.8103968943446701 0.8104156123437092 0.8104156128017881 0.8104156131504989 0.8290125760263235 0.8290125764415265 0.8290125768212606 0.8290541775678286 0.8290541779618746 0.8290541782927916 0.8290955701319385 0.8290955705613795 0.8290955708907691 0.8507273026781124 0.8507273030311278 0.8507273033535073 0.8508194230111651 0.8508194233461464 0.8508194236272208 0.8509109480958563 0.8509109484574885 0.8509109487355134 0.87548518328859 0.8754851836026507 0.8754851838877791 0.8756892151889665 0.875689215486577 0.8756892157357697 0.8758915521141333 0.875891552434128 0.875891552681139 0.9032059460688586 0.9032059463470289 0.9032059465822505 0.903657964023713 0.9036579642869695 0.9036579644923644 0.9041051558943431 0.9041051561716167 0.9041051563724734""".split()]
import sys
def deck(ht, T1, T2, ext, intf, funcs="", tol="1.0e-4", tend="1.0"):
    return f"""Species MTC test
&MESH
  mesh_file = "mesh.gen"
  interface_side_sets = 10
/
{funcs}
&PHYSICS
  heat_transport = {ht}
  species_transport = T
  number_of_species = 1
  materials = "glass"
/
&DIFFUSION_SOLVER
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = {tol}
  abs_temp_tol = 0.0
  rel_temp_tol = {tol}
  abs_conc_tol = 0.0
  rel_conc_tol = {tol}
/
&NUMERICS
  dt_init = 1e-4
  dt_grow = 5.0
  dt_max  = 10.0
  dt_min  = 1e-6
/
&OUTPUTS
  output_t   = 0.0, {tend}
  output_dt  = {tend}
/
&MATERIAL
  name = "glass"
  density = 1.0
  specific_heat = 1.0
  conductivity  = 1.0
  diffusivity   = 1.0
/
&THERMAL_BC
  name = "all"
  face_set_ids = 1, 2, 3
  type = "flux"
  flux = 0.0
/
&THERMAL_BC
  name = "x=0"
  face_set_ids = 10
  type = "interface-htc"
  htc = 0.0
/
&SPECIES_BC
  name = "sides/right end"
  comp = 1
  face_set_ids = 1, 3
  type = "flux"
  flux = 0.0
/
&SPECIES_BC
  name = "left end"
  comp = 1
  face_set_ids = 2
  type = "mtc"
  {ext}
  ambient_conc = 2.0
/
&SPECIES_BC
  name = "x=0"
  comp = 1
  face_set_ids = 10
  type = "interface-mtc"
  {intf}
/
&BODY
  surface_name = "from mesh file"
  mesh_material_number = 1
  material_name = "glass"
  temperature = {T1}
  phi = 1.0
/
&BODY
  surface_name = "from mesh file"
  mesh_material_number = 2
  material_name = "glass"
  temperature = {T2}
  phi = 0.5
/
"""

import os, sys, subprocess, base64, gzip, glob
import numpy as np
import h5py

exe, work = sys.argv[1], sys.argv[2]
os.chdir(work)
open('mesh.gen', 'wb').write(gzip.decompress(base64.b64decode(MESH_B64)))

def run(name, text, np_=4):
    open(name + '.inp', 'w').write(text)
    out = name + '_output'
    with open(name + '.stdout', 'w') as fh:
        r = subprocess.run(['mpiexec', '-n', str(np_), exe, '-f', '-o:' + out, name + '.inp'],
                           stdout=fh, stderr=subprocess.STDOUT, timeout=600)
    if r.returncode != 0:
        print(open(name + '.stdout').read()[-3000:])
        raise SystemExit('truchas run %s failed' % name)
    f = h5py.File(glob.glob(out + '/*.h5')[0], 'r')
    ss = f['Simulations/MAIN/Series Data']
    last = max(ss.keys(), key=lambda k: ss[k].attrs['sequence number'])
    s = ss[last]
    t = float(s.attrs['time'])
    cm = f['Simulations/MAIN/Non-series Data/CELLMAP'][:]
    phi = s['phi1'][:][np.argsort(cm)]
    return t, phi

def relerr(a, b):
    return float(np.max(np.abs(a - b) / np.maximum(np.abs(b), 1e-12)))

TOL = 1.0e-5
nfail = 0
def check(label, t, a, b):
    global nfail
    if abs(t - 1.0) > 1e-9:
        print('FAIL-CASE %s: final time %g != 1.0' % (label, t)); nfail += 1; return
    e = relerr(a, b)
    ok = e <= TOL
    print('%s %s: max rel diff %.3e' % ('ok  ' if ok else 'FAIL-CASE', label, e))
    if not ok: nfail += 1

tol = '1.0e-6'
fA = '''&FUNCTION
  name = "kfun"
  type = "polynomial"
  poly_coefficients = 0.5, 0.25, 0.25
  poly_exponents(:,1) = 1, 0, 0, 0
  poly_exponents(:,2) = 0, 0, 0, 1
  poly_exponents(:,3) = 0, 0, 0, 0
/'''
fC = '''&FUNCTION
  name = "kfun"
  type = "polynomial"
  poly_coefficients = 2.0, 0.5
  poly_exponents(:,1) = 1, 0, 0, 0
  poly_exponents(:,2) = 0, 0, 0, 0
/'''
fD = '''&FUNCTION
  name = "kfun"
  type = "polynomial"
  poly_coefficients = 0.3, 0.4, 0.2, 0.5, 0.1
  poly_exponents(:,1) = 1, 0, 0, 0, 0, 0
  poly_exponents(:,2) = 0, 1, 0, 0, 0, 0
  poly_exponents(:,3) = 0, 0, 1, 0, 0, 0
  poly_exponents(:,4) = 0, 0, 0, 0, 1, 0
  poly_exponents(:,5) = 0, 0, 0, 0, 0, 0
/'''

# A: k = 0.5*T + 0.25*x + 0.25; T=1 left, T=3 right -> ext k=0.5, interface k=0.5*3+0.25=1.75
tA, pA = run('A', deck('T', 1.0, 3.0, 'mtc_func = "kfun"', 'mtc_func = "kfun"', fA, tol))
tAr, pAr = run('Aref', deck('T', 1.0, 3.0, 'mtc = 0.5', 'mtc = 1.75', '', tol))
check('A (T-dependent k, ext+interface)', tA, pA, pAr)
# B: T=4 left, T=2 right -> ext k=2.0, interface uses max T=4 -> 2.25
tB, pB = run('B', deck('T', 4.0, 2.0, 'mtc_func = "kfun"', 'mtc_func = "kfun"', fA, tol))
tBr, pBr = run('Bref', deck('T', 4.0, 2.0, 'mtc = 2.0', 'mtc = 2.25', '', tol))
check('B (interface uses max T)', tB, pB, pBr)
# C: heat transfer off -> T = 0 -> k = 0.5
tC, pC = run('C', deck('F', 1.0, 3.0, 'mtc_func = "kfun"', 'mtc_func = "kfun"', fC, tol))
tCr, pCr = run('Cref', deck('F', 1.0, 3.0, 'mtc = 0.5', 'mtc = 0.5', '', tol))
check('C (heat transport off, T=0)', tC, pC, pCr)
# D: k = 0.3*T + 0.4*phi + 0.2*t + 0.5*y + 0.1 against reference solution
tD, pD = run('D', deck('T', 1.0, 3.0, 'mtc_func = "kfun"', 'mtc_func = "kfun"', fD, tol))
check('D (full (T,phi,t,x,y,z) argument list)', tD, pD, np.array(GOLD_D))

print('nfail =', nfail)
sys.exit(1 if nfail else 0)
PYEOF

mkdir -p "$SCRATCH/run"
python3 "$SCRATCH/check.py" "$EXE" "$SCRATCH/run" || fail "MTC behaviour checks failed"

echo PASS
