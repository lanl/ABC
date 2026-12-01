#!/bin/bash
# Hidden verifier: C_RATIO regularization of the time-domain Joule heat solver.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source tree inside the workspace.
if [[ -f $SRC/CMakeLists.txt && -d $SRC/src/truchas ]]; then
  TSRC=$SRC
elif [[ -f $SRC/truchas/CMakeLists.txt && -d $SRC/truchas/src/truchas ]]; then
  TSRC=$SRC/truchas
else
  fail "cannot find Truchas source tree under $SRC"
fi

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
# Build the TPL overlay this (2024-era) Truchas tree needs on top of the
# image's prebuilt TPLs: Petaca 23.11, HYPRE 2.23.0 (both from the
# truchas-tpl repository history at /opt/src/truchas-tpl) and a static Chaco
# library compiled from the bundled SEACAS sources. Files go to $1/{lib,include}.
build_tpl_overlay() {
  local out=$1 base=$2 work jobs d f sub n
  local tplrepo=/opt/src/truchas-tpl
  local chaco_src=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  jobs=$(getconf _NPROCESSORS_ONLN)
  work=$(mktemp -d "${TMPDIR:-/tmp}/tpl-overlay.XXXXXX")
  mkdir -p "$out/lib" "$out/include"

  git -C "$tplrepo" cat-file blob 06d30815db1f72318fc49790f2d2f8fb24e0b39e > "$work/petaca.tgz"
  tar -C "$work" -xzf "$work/petaca.tgz"
  cmake -S "$work/petaca-23.11" -B "$work/petaca-build" -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D CMAKE_Fortran_COMPILER=gfortran-11 -D CMAKE_C_COMPILER=gcc-11 \
    -D YAJL_INCLUDE_DIR="$base/include" -D YAJL_LIBRARY="$base/lib/libyajl.so" \
    -D CMAKE_INSTALL_PREFIX="$work/petaca-inst" -D BUILD_SHARED_LIBS=ON \
    -D ENABLE_STD_MOD_PROC_NAME=ON -D ENABLE_TESTS=OFF -D ENABLE_EXAMPLES=OFF > "$work/petaca.log" 2>&1
  cmake --build "$work/petaca-build" --parallel "$jobs" --target install >> "$work/petaca.log" 2>&1
  cp -a "$work"/petaca-inst/lib/* "$out/lib/"

  git -C "$tplrepo" cat-file blob 45c5c7b1ceee14a5a7c6636f101264ad64f9e03f > "$work/hypre.tgz"
  tar -C "$work" -xzf "$work/hypre.tgz"
  cmake -S "$work/hypre-2.23.0/src" -B "$work/hypre-build" -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D BUILD_SHARED_LIBS=ON -D HYPRE_ENABLE_SHARED=ON \
    -D CMAKE_C_COMPILER=gcc-11 -D CMAKE_INSTALL_PREFIX="$work/hypre-inst" \
    -D HYPRE_WITH_MPI=ON -D HYPRE_ENABLE_FEI=OFF > "$work/hypre.log" 2>&1
  cmake --build "$work/hypre-build" --parallel "$jobs" --target install >> "$work/hypre.log" 2>&1
  cp -a "$work"/hypre-inst/lib/libHYPRE.so* "$out/lib/"
  cp -a "$work"/hypre-inst/include/* "$out/include/"

  mkdir -p "$work/chaco"
  for sub in "$chaco_src"/*/; do
    [[ -f $sub/CMakeLists.txt ]] || continue
    tr -s ' \t\n' ' ' < "$sub/CMakeLists.txt" | grep -o 'add_sources(chaco[^)]*)' \
      | sed 's/add_sources(chaco//;s/)//' | tr ' ' '\n' | grep '\.c$' | sed "s|^|$sub|" || true
  done > "$work/chaco_srcs.txt"
  n=0
  while read -r f; do n=$((n+1)); echo "$f $work/chaco/$n.o"; done < "$work/chaco_srcs.txt" \
    | xargs -P "$jobs" -n 2 sh -c 'gcc-11 -O2 -fPIC -w -I'"$chaco_src"'/main -I'"$chaco_src"'/util -c "$0" -o "$1"'
  ar rcs "$out/lib/libchaco.a" "$work"/chaco/*.o
  rm -rf "$work"
}

# If the image TPLs have not been made compatible with this tree, assemble a
# compatible prefix in scratch space.
if [[ ! -f $TRUCHAS_TPL_DIR/.abc-runner-compat-tpl ]]; then
  echo "== assembling compatible TPL prefix in scratch"
  BASE_TPL=$TRUCHAS_TPL_DIR
  NEW_TPL="$SCRATCH/tpl"; OV="$SCRATCH/tpl-overlay"
  mkdir -p "$NEW_TPL/lib" "$NEW_TPL/include"
  for d in "$BASE_TPL"/*; do
    case $(basename "$d") in lib|include) ;; *) ln -s "$d" "$NEW_TPL/";; esac
  done
  for f in "$BASE_TPL"/lib/*; do case $(basename "$f") in libHYPRE.so*) ;; *) ln -s "$f" "$NEW_TPL/lib/";; esac; done
  for f in "$BASE_TPL"/include/*; do ln -s "$f" "$NEW_TPL/include/"; done
  build_tpl_overlay "$OV" "$BASE_TPL" || fail "could not build TPL overlay"
  for f in "$OV"/lib/* "$OV"/include/*; do
    rel=${f#"$OV"/}; rm -rf "$NEW_TPL/$rel"; cp -a "$f" "$NEW_TPL/$rel"
  done
  export TRUCHAS_TPL_DIR="$NEW_TPL"
fi

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A12 -m3 'FAILED\|Error' "$SCRATCH/build.log"; fail "build failed"; }

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && { EXE=$c; break; }
done
[[ -n $EXE ]] || fail "truchas executable not found"

echo "== existing EM regression tests (em1, em2)"
listing=$(/opt/truchas-tools/test-truchas.sh -N -R '^em[12]$' 2>&1)
echo "$listing" | grep -q 'Total Tests: 2' || fail "em1/em2 tests not registered"
TEST_JOBS=2 /opt/truchas-tools/test-truchas.sh -R '^em[12]$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -40 "$SCRATCH/ctest.log"; fail "em1/em2 regression tests failed"; }

# --- Test problem -----------------------------------------------------------
CASE="$SCRATCH/case"; mkdir -p "$CASE"
base64 -d > "$CASE/meshes.tgz" <<'B64'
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
Hs/s8c4eD+3x0h5PVZxdqCXH4y5aFnX/7O8buU+W7f7L9j2ji+gfyfHje/e5ie8tPhcx2t72x5/GJXJHTBsX0DbxK3phvUGHngxo
m/gX+UG1o1m1bO3a/vg58/BTuXXqBrRN/N3SaeQD1zwa0Dbxe5fokZ5x3NY+4Y//U2u+eO/BRrZ2Y7NPsO8bdFv74TKn2x+dPi3R
1m5r/H7wyWfrl1p+JKCt9f5LC9epc293t7dNXDt1cHl22cFbbe0tRc23J2JB/OakYQuNLLl/Ts0xdStp6f45b/66OrKRkSfHHGnd
d+5clrMDrhdeuXet2W06Ghm0OXKC7+5uWrrPPbE8tqWvgZEnJhxr+8bkMizDA64X9nC3zw58ucnIoKDPRh6delBL90+np9V0ub41
8kTc/YvqbT/OMnCfr+JOC1v7ejOeilNrWL5m4piSMQHxzh4P7fFSxdHFRqo4u4LlchOP7XGZpY4/5n5V25xPwnGqjolbKo61MnFN
xbkKRtrjoT1e2uOpPd7q+GyPyyw57mwz98vxyNyvilPTTNxScayvkfZ4Z4+H9nip4mhlIwvG27ImHtvjMsu3jhQu3UXIovhOf/H6
/9/aznr4a/f/1dp/NH049/vbtP8oL33Kn8/r+y2O/rRehZ7/GRfbPC6uie38z/gmCc2c8z9/j5ft/E/6PeIlOP/TRc8R/8v5n8S1
n/95mQg4/9PKM8nPo7yY2AI8db5njo2XoM5EzMezju8MopyC850nOkyc/zzRoAC+Gm9XID/+/Hx1nujXgfwEzf9/O0+0YcHzRNnT
FHqUqPW3Zfr7dTHPEp1Kf8+/yLNEQ0hPF3GWaAitieKcJYrrhpwR/91ZouHqlos6S5TyG0LDRZFniVo8yqso5lmi8gj4+c8yjWde
uO26eRjqkXzjF8IrfbN9/Hj/+BEFxw8ai0uE5xs/gXllCl63JNZ/ZP7xC+FFj7KPn+Afv2zB8WsvEKJqqijyLNXQr+g3NKJYZ6kS
tz2th2KepdqF/m5bzLNUuyWL//os1W50D/azVHUeZWFnlgZ3bdv1ttbmPkIwZ91GicCzVHUO5kVcKyJGiJ4/i8CzVHX+5kVci6Z2
EP02pZhnqQ6v+hc8S1VD5+3S7+88QuVAUQ4E5T3onEid66jzGHV+os471PmElCeo8/90XLCfkXexsK5xqWtvHPnbSqFWN/2thH7P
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
8uLfrvvw4t+uffLi364D8eLfroXy4t+uC/Hi366N8uLfrhPx4t+ulfLi364b8eLfrp3y4t+uI/Hi366l8uLfrivx4t+urfLi364z
kbVrutaqgazjwboTWXflKbJ2OrT+CutQvPgPrcXy4j+0HgvrUrz4D63N8uI/tD4L61S8+A+t1fLiP7ReC+tWvPgPrd3y4j+0fgvr
WLz4D63l8uI/tJ4L61q8+A+t7fLiP7S+C+tcvPgPrfXy4j+03gvrXrz4D6398uI/tP5L18E09OIfa8Hsuu1onROtc6J1TrTOidY5
0TonWudE65y/1zpnjj6zf6d56nLaM1luBvZNRt56X/PLNs1TkmfKNdds0XzzruaczZp3Nmnu2aj5Z4PmIOyXJjWb1CFSS0iNILUI
9kuWukhqNqkbpD6R2kfqOKkhvGdVqA6S2k7qCalbpCaSek/qD6lhpIaSGlDqD6lnpIaSulBqEqltpK6SWlHqFKlzpNaS+lFqF6l5
pP6SGhP7Jl+KPZOlBkQtJXVefXsmSz0oNVd9eyYHTV1dVt+eyVJnSu2G+udS75kstZXUVJd6z2Sp26RO+1vtmQzGO4kw9lGMIRY9
Vhn7BMcQxxh/j+WmZA+O0fPAHsxNHY7T88M7UXNqj1U9Ro+NN+HvS/HG34sYezjHOyx6Il2HRGpvbvw9oOXYJBP+/pVk/L2MsQd0
ksOiX2n897UrqT3R+HtIy7EpJvx9LsX4eyFjD+kUh0Vvbfz3v9bUfqXx96CWY9NM+PthmvH3UsYe1GkOi55u/PfJdGpvbfw9rOXY
tib8fROxhthoZ/z3T7DomcZ/P82k9nTj74Etx2aZ8PfXLOPv5Yw9sLMcFj3b+O+72dSeafw9tOXYjib8fbij8feCxh7aHR0WvbPx
3587U3u28ffgxns07Hn/7WuUu6ieQwz/3zP+O3kOcY765PfyGGLEn7A8b2Kp/VrVuyk3MX78gxHf1+lx8gyMI0b8Xaf+ujnM9vju
OGLE9w3qW55ZCcSIP+wlfr3DbI9nQwIx4vsf1bc8Y1sSI/6wF/k/OMz2eDa0JEZ836i+Jd+lEiP+sJd5d4fZHs+GVGLE9w/Ut+Th
NsSIP+yFfpPDbI9nQxtixHcP9S15PIMY8Ye91G92mO3xbMggRnzfor6lxmlPjPjDXuw/dJjtM0343u2Zxo/vgPoOGn/vduzV3l4Z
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
Gzcbtvy+8VbW/f0kjgtesfPfb+x2ql+wceC9jJSTkxyeGIxP6HpNr6MmmPjA11/9dNMxh2uDLd/vEDOu/6BgyvdiH4lptCKCU195
aejUHvuCaWPX3nBPh94RnHZiQlHB+eXBtu1O5sf96YcRnJ6X2faWLo8FM5tuSxw9/NsIzhiZkNwr97tgVsaEzz4auT+C2xVlP9/t
DwODWbt6Lez/x3ERnKnXAbJ9uIy4rl/HzvvRc8NzIYNNyt6MuXDidStbdj5c0yyu3MpW009XPFf6pZXpfXaadnFbrMzsevXWnl+d
sjKr6nzL3j12WNmh0fB9cb9t58vyLw8Xn9tgZbaeL2RrR16pMnl2Xqc9N04Ltlo/YGSH07dZWff3p+xxqQfumDcm8G6w5Xvtul/9
46URnDLkn1PO/v7eYFJF/LC7yr8fwckjCtev+Y8pwcSFXz/ywIqYCE78avy+2seqgy2aNemWuznT4axg8+7rZ5bGzg3GJSUkv/qD
YRHcaG/JK2OWTgvGdC5sNvWaJS4H/nPF0A92HfkqcGHy/rtSJsQ4fEXgXNOkqyY/eV3gTIORaY/FH3P46MXiKeJ3cDqx16dn+s13
eJ7PwUG/SAykOpxs+czNL6fsfO+cw2ctn91QUV3WcojDD0Wch7tO+puPHl22vvmtVl4YMODVd0b8QeWJwLfTG6eMuPUllcWB79qv
nBT75xLIoPq18orz6YuTO3a3MmZDTdWit5+wstHHTz28esyfrGx86lefHzq63som6gcybvqSsRMXb7WyedyMzJEZT1oZ/2LpjhvG
7VBZEUz4fP7htbc/rvKJYKL6gcxQ2fbV0XecOZlqJf6e/mzb6xNblKpcHWyz4dxVjz74upWtbwtmHR03yMqU7s9Pa9Un0cqkkms/
7BpTZmWzW+7sM39+hsp2wYazp/3Tps82qNwY+KJixZrvV/ZUGXDvVzBd5VXLyhu88ckHKqvs39u82qVfzd5BVrb+YlPaoplHrUxd
1mR59pfJVibvm124OvcnViaO6/naydVJVjZ9bPgjh28NqAwGG9yd1K/vmY4qcwKfz+j7zbq+jVU2iTjfNirTVsWXDT0120r8vfWG
HiOXzUi0stXVs1ttXZ9qZUqTqq6/HL/bypZDpq27ffBiKxPm/+aTnms/VlkdjC2akdfp/CCVDwVNUsnAj87OV7kg8Mdep3rdtL1S
5f6I8810JJ7n7vPfzQM4rr58Ul8+qi+f1ZcP68un/3M+Pqb5+27N34+7rHXAWKc+AB93r2fE9XXzjZuP3Hzl5jM337n50M2Xbj6t
y7MlkJqH74Ws7/zxCZxp0f+7yg+n6PO/q5V1f59kj6vLH38OXJjxb0suxE9x2c8/3a4onZg/PYJt/kot6TTiaEEE2/yX+H7bE2Pa
O9zBz5+La39Tmp0TwTb/7rl70lM3zY1gm78/MANGjvrM4dN+HTAv661fHu7qcLeL1hOQeA4nnOtzYkF+L4dvs8/9xmde79x05bEI
xnX+7uaGZy9s6++yzWtnD68c1+JXex3eU999Dsa/cv3uhx4vsbJRdVHW1JzWkIFvy1/alN2gq5Vnph770ZAXX1T5QoS/5mmD279w
6x1WxuxOfHrsg/dDBi4sWnltj7FdrDz99KnbNj+boLJ5hL+4Ofcfr/lkp5UxMccnnZh3GDLwzbn8rIYNv7Dy9HVPvtap8jOVn17s
363552aVt9jvq8tTZSrfsXmsTmZG5Ds3H7r5si6PLrGyLs+uUrnyonk5wznf8DwUa8+3Lk9l27xVl8d62rxWl+eSrXTzoZsv3Xzq
5tuL5eV053zr8s8+5CN7vnV5Kt/mrbo8NsRKN9+5+dDNl3V5NM3K8Hzb4qJ5WWXgWJ3cUo8MXETWd9zfe/ul/p7Ljf/a38Plcl8u
1/a/9Xn9pef3v+VL7f//yt//17iMnu+l5egn+ol+op/oJ/qJfqKf6Cf6iX4u789/AS2fKqUA8AAA
B64
tar -C "$CASE" -xzf "$CASE/meshes.tgz" || fail "mesh extraction failed"

# make_deck NAME C_RATIO_LINE CHI_CONDUCTORS_LINE CHI_AIR_LINE
make_deck() {
  cat > "$CASE/$1.inp" <<DECK
Quarter cylinder (two conducting layers) surrounded by non-conducting air.

&MESH
  mesh_file = 'em-qcyl-hex-void.gen'
  coordinate_scale_factor = 0.01
/

&EM_MESH
  mesh_file = 'em-qcyl-tet.gen'
  coord_scale_factor = 0.01
/

&PHYSICS
  materials = 'conductor1', 'conductor2', 'air'
  heat_transport = .true.
  electromagnetics = .true.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 5.0e-3
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 5.0e-3
  nlk_preconditioner = 'hypre_amg'
  pc_amg_cycles      = 2
  nlk_tol = 0.001
/

&OUTPUTS
  Output_T = 0.0, 5.0
  Output_Dt = 5.0
/

&NUMERICS
  dt_constant = 5.0
/

&ELECTROMAGNETICS
  steps_per_cycle = 12
  steady_state_tol = 0.01
  max_source_cycles = 4
  cg_tol = 1.0e-10
  cg_max_iter = 1000
  $2
  output_level = 2
  graphics_output = F
/

&INDUCTION_SOURCE_FIELD
  frequency = 1000.
  uniform_strength = 2000.
  orientation = 'z'
/

&ELECTROMAGNETIC_BC
 name = 'x,y==0'
 type = 'pec'
 face_set_ids = 2
/

&ELECTROMAGNETIC_BC
 name = 'applied H field'
 type = 'ih-hfield'
 face_set_ids = 1
/

&BODY
  Surface_Name = 'from mesh file'
  Mesh_Material_Number = 11
  Material_Name = 'conductor1'
  Temperature = 300.0
/

&BODY
  Surface_Name = 'from mesh file'
  Mesh_Material_Number = 12
  Material_Name = 'conductor2'
  Temperature = 300.0
/

&BODY
  Material_Name = 'air'
  Surface_name = 'background'
  Temperature = 300.0
/

&THERMAL_BC
  name = 'whole boundary insulated'
  type = 'flux'
  face_set_ids = 1
  flux = 0.0
/

&MATERIAL
  name = 'conductor1'
  density = 200.0
  specific_heat = 150.0
  conductivity = 0.1
  electrical_conductivity = 5.0e4
  $3
/

&MATERIAL
  name = 'conductor2'
  density = 200.0
  specific_heat = 150.0
  conductivity = 0.1
  electrical_conductivity = 1.0e5
  $3
/

&MATERIAL
  name = 'air'
  density = 1.0
  specific_heat = 1000.0
  conductivity = 0.1
  electrical_conductivity = 0.0
  $4
/
DECK
}

# run NAME -> 0 on success; output in $CASE/NAME_out/NAME.h5
run_case() {
  ( cd "$CASE" && timeout 600 /usr/bin/mpiexec -n 1 "$EXE" -o:"$1_out" -f "$1.inp" ) \
    > "$CASE/$1.stdout" 2>&1
}

need_ok() {
  run_case "$1" || { tail -30 "$CASE/$1.stdout"; fail "run '$1' failed unexpectedly"; }
  [[ -f $CASE/$1_out/$1.h5 ]] || fail "run '$1' produced no output"
}

chi() { python3 -c "import sys; print(repr($1))"; }

echo "== running test decks"
# Baseline (no C_RATIO) and its cross-checks.
make_deck base "" "" ""
need_ok base

# C_RATIO = 1e-5 vs. equivalent physical permittivity in the air only.
R1=1.0e-5
make_deck cr1 "c_ratio = $R1" "" ""
make_deck eq1 "" "" "electric_susceptibility = $(chi "1.0/$R1**2 - 1.0")"
need_ok cr1; need_ok eq1

# C_RATIO = 1e-4 with non-zero susceptibility everywhere: only zero-sigma
# cells must have their permittivity divided by r^2.
R2=1.0e-4
make_deck cr2 "c_ratio = $R2" "electric_susceptibility = 2.0" "electric_susceptibility = 3.0"
make_deck eq2 "" "electric_susceptibility = 2.0" "electric_susceptibility = $(chi "4.0/$R2**2 - 1.0")"
need_ok cr2; need_ok eq2

# A mild value of C_RATIO.
R3=0.05
make_deck cr3 "c_ratio = $R3" "" ""
make_deck eq3 "" "" "electric_susceptibility = $(chi "1.0/$R3**2 - 1.0")"
need_ok cr3; need_ok eq3

echo "== invalid C_RATIO values must be rejected"
for v in 0.0 -0.5 1.5 2.0; do
  make_deck bad "c_ratio = $v" "" ""
  rm -rf "$CASE/bad_out"
  if run_case bad; then
    fail "C_RATIO = $v was accepted (expected fatal input error)"
  fi
  echo "   c_ratio = $v rejected"
done

echo "== comparing Joule heat fields"
python3 - "$CASE" <<'PY' || fail "Joule heat comparison failed"
import sys, h5py, numpy as np
case = sys.argv[1]
def joule(name):
    with h5py.File(f"{case}/{name}_out/{name}.h5", "r") as f:
        grp = f["Simulations/MAIN/Series Data"]
        s = sorted(grp.keys(), key=lambda k: int(k.split()[-1]))[0]
        return np.array(grp[s]["Joule_P"][:], dtype=float)
def rel(a, b):
    return float(np.max(np.abs(a - b)) / np.max(np.abs(b)))
ok = True
base = joule("base")
# Default (no C_RATIO) must leave the solver unchanged.
REF_SUM, REF_MAX = 514896.9619353482, 13692.544324606135
if not (abs(base.sum() - REF_SUM) <= 1e-6 * REF_SUM and abs(base.max() - REF_MAX) <= 1e-6 * REF_MAX):
    print(f"baseline Joule heat changed: sum={base.sum()!r} max={base.max()!r}"); ok = False
for cr, eq, mind in (("cr1", "eq1", 1e-3), ("cr2", "eq2", 1e-5), ("cr3", "eq3", 0.0)):
    a, b = joule(cr), joule(eq)
    d = rel(a, b); db = rel(a, base)
    print(f"{cr}: rel diff vs equivalent-permittivity run = {d:.3e}; vs baseline = {db:.3e}")
    if not np.all(np.isfinite(a)):
        print(f"{cr}: non-finite Joule heat"); ok = False
    if d > 1e-7:
        print(f"{cr}: does not match eps -> eps/r^2 in zero-conductivity cells"); ok = False
    if db < mind:
        print(f"{cr}: no effect relative to baseline"); ok = False
sys.exit(0 if ok else 1)
PY

echo PASS
