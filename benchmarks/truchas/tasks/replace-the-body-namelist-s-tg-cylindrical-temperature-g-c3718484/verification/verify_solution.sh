#!/bin/bash
# Hidden verifier: BODY namelist TEMPERATURE_FUNCTION (FUNCTION-namelist based initial temperature)
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
# The task tree may be the workspace itself or a 'truchas' subdirectory of it.
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "VERIFY: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas source tree at $SRC"

# ---- legacy Truchas (2015-era) build recipe for this container ----
# usage: legacy_build SRC_TREE WORK_DIR   -> prints path of the truchas executable on success
legacy_build() {
  local src="$1" work="$2"
  local csrc="$work/src" bld="$work/build"
  mkdir -p "$csrc" "$bld"
  rsync -a --delete --exclude '.git' --exclude '*_output' "$src"/ "$csrc"/
  python3 - "$csrc" <<'PYEOF'
import sys, os, re
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)
edit('src/packages/pgslib/src/interface/globals/pgslib_type_module.F',
     lambda s: s.replace('INTERFACE OPERATOR (.EQ.)', 'INTERFACE OPERATOR (==)'))
def mm(s):
    if 'amesh_tmp' in s:
        return s
    s2 = re.sub(r"call plist%set \('mesh', any_mesh\((\w+)\)\)",
                r"amesh_tmp%mesh => \1\n          call plist%set ('mesh', amesh_tmp)", s)
    if s2 != s:
        s2 = s2.replace("    type(simpl_mesh), pointer :: smesh\n",
                        "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: amesh_tmp\n", 1)
    return s2
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
edit('external/cmake/ExternalProject_NetCDF.cmake',
     lambda s: s if 'pgiFortran' in s else s.replace(
        'build_whitespace_string(netcdf_cppflags \n                        -O -DNDEBUG)',
        'build_whitespace_string(netcdf_cppflags \n                        -O -DNDEBUG -DpgiFortran)'))
for f in ('external/templates/hypre-build-step.sh.in', 'external/templates/hypre-install-step.sh.in'):
    edit(f, lambda s: re.sub(r'^make (all|install)', r'env -u MAKEFLAGS -u MFLAGS make \1', s, flags=re.M))
PYEOF
  mkdir -p "$bld/fakepy"
  local npinc
  npinc=$(python3 -c "import numpy;print(numpy.get_include())")
  cmake -S "$csrc" -B "$bld" -G "Unix Makefiles" -Wno-dev \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DENABLE_MPI=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DPYTHON_EXECUTABLE=/usr/bin/python3 -DNUMPY_INCLUDE_DIRS="$npinc" -DNUMPY_VERSION=1.21.5 \
    -DPYTHON_include_DIR="$bld/fakepy" -DPYTHON_LIBRARY=/usr/lib/x86_64-linux-gnu/libpython3.10.so.1 \
    -DENABLE_ExternalSearch=OFF -DCMAKE_INSTALL_PREFIX="$bld/install" \
    -DEXODUS_INCLUDE_DIR="$bld/install/external/include" \
    "-DCMAKE_Fortran_FLAGS=-fallow-argument-mismatch -fallow-invalid-boz -ffree-line-length-none" \
    "-DCMAKE_Fortran_FLAGS_RELEASE=-O2 -ffree-line-length-none" \
    "-DCMAKE_C_FLAGS=-std=gnu99 -fcommon -Wno-implicit-function-declaration -Wno-int-conversion" \
    "-DTruchas_PREPROCESSOR=cpp;-traditional-cpp" \
    "-DPGSLib_PREPROCESSOR=cpp;-std=gnu89;-C;-ffreestanding" \
    "-DUbikSolve_PREPROCESSOR=cpp;-std=gnu89;-C;-ffreestanding" \
    > "$work/configure.log" 2>&1 || { echo "configure failed; see $work/configure.log" >&2; return 1; }
  local jobs=${BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}
  (( jobs > 64 )) && jobs=64
  make -C "$bld" -k -j"$jobs" > "$work/build.log" 2>&1 || true
  make -C "$bld" truchas_exe > "$work/build-exe.log" 2>&1 || true
  local exe
  exe=$(ls "$bld"/src/truchas/t-* 2>/dev/null | head -n1)
  if [[ -z "$exe" || ! -x "$exe" ]]; then
    echo "truchas executable was not built; see $work/build.log and $work/build-exe.log" >&2
    grep -E "Error:|error:" "$work/build.log" "$work/build-exe.log" | grep -v "python\|Python" | head -40 >&2 || true
    return 1
  fi
  echo "$exe"
}


echo "VERIFY: building Truchas from $SRC (serial, Release) ..."
EXE=$(legacy_build "$SRC" "$SCRATCH/work") || fail "build failed"
echo "VERIFY: executable: $EXE"

REF_B64="$SCRATCH/ref.b64"
cat > "$REF_B64" <<'REFEOF'
eNrtneuuJclxnV+F4G+qkfeLX8XgD0GSbQESJBiCDEPgu3t9KyJ39xAwQBmawVhzhux9TmfXrsqKjIxbxor4t9//97/+57/6n3/9
t7//L7/7r//2+7/533/zD3+nX8sffvf7f/n7f/Sv3/yXv/vHf+aS+m3cM3tfvfRd5t7rD7/z2K5r93n6bbfNHDtnrz7aXnv2EWO3
jNXbXKfdVfK6W287tehut/Y31tsuZ49SV207x8a4VY+so8yTQ3Pe0op+tnFzKnfNtfZuY9bzvrlHq23p0WeXd9mps6+zZu2l9De2
1yj9lD3ei129TutV8+n3PfSuKhqUtsr6XHVWW5rxGZ+L7hl71Hp1x/YHkXEW/Vdnm2efW9ZnrPbd2636p9XfWD91rLubXuVzHXM6
euIon+tq61OTuaLI57p69Jq16+Lv321zH61Onz88o4/eW9PK/DCXMcrdV/92vz9jznJGa4fvvuvW1oTbvD8+Q0SrR2tUf5jfFYX3
6HV9n1+tmvSau/FueV1tp2t16irfn6H3X33d1UyrP/7pD7/7zp2zth/5c/6EP8WW4sI+1py6R/NyaEx3uq1VmOq2GKtlnwZVeZeZ
Y1pZMV3VLyO/qtmNpsUUj7bzvtq3+E2rtFcdOTTm7necob0RbKGx2es8Vy98av+M3T3FyfrTz80xTVbcVE+Z601kl7G7lmhplm9o
aLXFd2fP4GzGxEwDVmY9c+wUPXBrN81V31NP0+21B5p++z7mt6riPR5bvolclQmKkzV262dMr9+ndvQo+41pJiJr837OMdG37LXm
WYf9HmMi56qbBb6fMW1X8eyZmvnJsT60EHCu/rzrtHGGHj31uuc9YyymoqFW57tuDr2XdqXW/U15tVlWQWRIYuSY3kw7quuqUt/t
2GdansHOXTl2xSZshvZ2gW5eYBd4VNR5Y+LXJQ7Sp3bdH//0R7FhCtO/+m//8E//60uifknUX69EhablV/zx75T4+yI5tDPOfVJQ
i6QXPWXc9oSlpLsEvjiKnf+kuyRUnVB+fL7a2xD5tOHL/ohtXaRlFL/P8pTA0C6Q1NeTxneJjzBnQOLyCfeOllhF26e+Ia1j31Mb
/NSPcJcY331MuOiNHW1psZoETHtqRpK3sPf0/Tcy+tas9Or7u2hfUhMSxrXrxp+xM5GCC8nwxLjIhoZr4/SPuO93S4D03fZHtMNG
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
DImQ4lt5WlrsFn6JxJP2CcapDMGwL+W3a3MObNNVfdyjm8kLwRuV8aqneBJaTcld5Gc9N0jfZY7qe5PZ16C8niTPRKt7GbdhiutO
WFzrtEc8UUJRbKM5cWoVpNfiyCiUWJBciqHTOUiSob04nthpxuvVuv7bmnQQApGhK+SjyxsO41vGK3IZd77epE0ZPkb40BSzfmAE
4zWE7yKJKuWixZgcsYRVHeEEzXMuy/Bpiar9O3EIb5jQWPSyzjm4mTUIsfF3tphblH3TaqwP0p6YxI2hMicSjQh5OBNIkYb3pIUq
4RGiNCQTJDEgbd5+InMbCm7foLPuKSWknbZwdHwvueObYPreO6gl/pRD0FlE/F/fiuCITxV5iGmDnyq3ruCf7PWrMe6+h+LaX3zq
V37tJzBfH18fXx9fH18fXx9fH18fXx//gR9NTt7Z07+U1fwLeRz+ZctnjV9qXkNWkH+RcR8js+c1491nvPv0d5/27tPefeq7T3n3
KXGf+uZT33zqm09986lvPvXNp7751Def+uZT33zqm09986lvPvXNp7751DefL/p80eeLPj8ffcq3mf+m3/KW+i1nUr6t/IJ+y+fo
t5xe+bY/d9n5cP223v32ffc77d3vzHe/c9/9bnv3u/Pd736IUr7P/fPK5UOp+nmh+qFD/ZCvfajevhPnQ9P2WYr+oVj/ELp/1md8
yDi+U/+89/2i3xf9vuj3/yf9/uw49v7kOLYyN9JXWos04R+CdnWdu0ofkwDug350zgpIZ9/gSSLZ1gmktXXC0CeScs/mJGuNe8r0
SYxoeVY9Y5PztWsbI6m1CWOX0XXZirGzyu6cD9TanBeGROdOBOX5f4/7aeqL9JJaNBJJuRqYY5NZQ67IifuV1ttyvv3eNxKVi77b
5uoE5KeThsUJLHsZDYTD9TkKq+4MhjImMe8ATXBQxBlGrZqzc//9XE5IiNgCqplfB8VfH18fXx9fH7/WD7Rtk7Re3dkMM3XPPOA5
agC7AmMo3Q6qhVxgkoKt34pPOcmyRrMEULK1wUHvAHhYZyDRCqfKGiYN5krLhT4CqzFI0asckMczrIc6Ku3u6WfUI/009pEanW3E
GPkNuxvtBFwwdJS+obtx6HlGrQFUIM+ExOcxgMqdmLMU8HXWOrmvaekAnTobfEvfJfXqLaO0KSVMArefcTSTRhotGRE74ERYK1dz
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
WvLeP6y3PV3OTPqTenovKv6wgSJcyttu/HctQa3BBOI9sLbQmnpmwWgUP0C4UnfxhGQ9TtSyqQhUOcZkieG+YojUdP+Jpp3js4AS
aWlmPm3OzjlHJ1CTuVsEUNH0mxPTZL7LeQ11o/QeyXyyugo1fTq6/Z272pjlfGm+2IQlKIWEMMGT9TandbKX0n/Qa2tDOohRbhr8
1dK52oY6NUXeLq7XrFc4q6UyLK5WhWiTER3+M+FpqlU42S5S1xoVey5GN/WKMl2QKDgRmm2keXJeDSw0px79MR4h2VVwAj+MZ4D8
Wa5Y9QPjETXiTDec6mC88ILyrCX5DuF5ybn78F1FmInjR/CO+Q7TlOK4I1SSj4s5mpoO+bTHd0QVJZC264kG2xHiJt4iufkk3qbk
nXYiMeKnbEd3BmPBtlrJdhS01AtQHDclHtYqgg3DNcWWC9Jw+I2MjK8SGbpo4YimpLKV1YnXhj5/2ROXWpw++etRwS4yBgt5HFRs
sBTw+RAyFNdTlD+P68RMHGg6zyCZDulcG5WQ8yjVRbCHjWKqXyTXuRqYhDka+/HdIYRaXO2zpsTDKHAhqNFSD1a8eMSlzOVA85vv
SKqVBmF7908+QeVk0RHkx3cEbZjPzOgObMdJSWD4s/q2+E7cUyjxJnf7MV7niHhh4qc3YsbTtF2nJcPgwXiSxgTIM+qTjAe2P6Tx
Y7vlo93dfwSkj78QkD6/RbLs18/f6s9Im/76+dv86bKfXz9/wz8DSvH187f5k3JI+yc/Z8qH9/PP//3r53/un3++/r+1n73+tn8G
8O63+/Nr/X+kx0i58Nv9OdNO/q3+/Fr/n9Kj15/+fPvk/fzzf//6+Z/755+v/2/r5xeA8v+tFvz5ISI7f6FuPf6Y3ypVtOui2Usp
WYuYA48GsA+cYDbvAOlB2xXqVNcYIp+RQ/rVsiRu5SC2kXlCa478YgOLB9pw9ujnoSHSNp06OcYbAgdJ5k71QbyHyAUshtbN/W5G
4WwSILszn1w4mVq2BrZ8eptQcprjcOCLWdCZqtOcox3OiX/2BYasgCTPBZvRowJunTTorHUZXpMvySEE+fH7nNuS+pMDhwO+5g0t
utkUEg32eEMTOIYRuOcNdUo/FDKM+uvy4sx7MgtOe1e1u13vvJb6yLqaAQSz3PmqSI/pQsYkX2SHFfGAGINEk5PFoEVK2vDQzISG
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
REFEOF

RUNS="$SCRATCH/runs"; mkdir -p "$RUNS"
FAILS=0

run_deck() { # dir deckname -> rc
  local dir="$1" name="$2"
  ( cd "$dir" && timeout 900 "$EXE" "$name.inp" > "$dir/run.log" 2>&1 )
}

# ---------------------------------------------------------------------------
# Part 1: the five converted regression decks in the solver's tree must run
# and reproduce the original initial and final temperature fields.
# ---------------------------------------------------------------------------
for t in gap-rad gap-rad-flow htvoid1 htvoid2 htvoid4; do
  d="$RUNS/$t"
  if [[ ! -f "$SRC/test/$t/$t.inp" ]]; then echo "VERIFY[$t]: missing test/$t/$t.inp"; FAILS=$((FAILS+1)); continue; fi
  mkdir -p "$d"
  rsync -a --exclude '*_output' "$SRC/test/$t/" "$d/"
  if grep -qiE '^[[:space:]]*tg_' "$d/$t.inp"; then
    echo "VERIFY[$t]: deck still uses tg_* keywords"; FAILS=$((FAILS+1)); continue
  fi
  run_deck "$d" "$t"; rc=$?
  if [[ $rc -ne 0 ]]; then echo "VERIFY[$t]: run failed rc=$rc"; tail -n 15 "$d/run.log"; FAILS=$((FAILS+1)); continue; fi
  if python3 - "$d/${t}_output/$t.h5" "$t" "$REF_B64" <<'PYEOF'
import sys, json, zlib, base64
import numpy as np, h5py
h5, name, refp = sys.argv[1:4]
ref = json.loads(zlib.decompress(base64.b64decode(open(refp).read().replace('\n',''))))[name]
f = h5py.File(h5, 'r')
sd = f['Simulations/MAIN/Series Data']
keys = sorted(sd.keys(), key=lambda k: int(k.split()[-1]))
cm = f['Simulations/MAIN/Non-series Data/CELLMAP'][()]
def field(k):
    a = sd[k + '/Z_TEMP'][()]
    A = np.empty_like(a); A[cm - 1] = a
    return A
ok = True
first = field(keys[0]); r0 = np.array(ref[0]['temp'])
if first.shape != r0.shape:
    print('  shape mismatch', first.shape, r0.shape); sys.exit(1)
rho = sd[keys[0] + '/Z_RHO'][()]; R = np.empty_like(rho); R[cm - 1] = rho
mask = R > 0.0   # temperature of completely void cells is not meaningful
e0 = np.max(np.abs(first[mask] - r0[mask]))
print('  initial Z_TEMP max error over %d non-void cells = %.3e (tol 1e-6)' % (mask.sum(), e0))
ok &= e0 <= 1e-6
last = keys[-1]
cyc = int(sd[last].attrs['cycle'][0]); tm = float(sd[last].attrs['time'][0])
e1 = np.max(np.abs(field(last) - np.array(ref[1]['temp'])))
print('  final cycle %d (ref %d), time %.6g (ref %.6g), Z_TEMP max error = %.3e (tol 1e-6)' % (cyc, ref[1]['cycle'], tm, ref[1]['time'], e1))
ok &= (cyc == ref[1]['cycle']) and abs(tm - ref[1]['time']) <= 1e-9 * max(1.0, abs(tm)) and e1 <= 1e-6
sys.exit(0 if ok else 1)
PYEOF
  then echo "VERIFY[$t]: ok"; else echo "VERIFY[$t]: temperature mismatch"; FAILS=$((FAILS+1)); fi
done

# ---------------------------------------------------------------------------
# Part 2: hidden decks exercising TEMPERATURE_FUNCTION directly.
# ---------------------------------------------------------------------------
H="$RUNS/hidden"; mkdir -p "$H"
cp "$SRC/test/1d-ss-hc-xlinear-hex/cube-hex.g" "$H/" || fail "missing test/1d-ss-hc-xlinear-hex/cube-hex.g"
cp "$SRC/test/gap-rad/gap-rad.g" "$H/" || fail "missing test/gap-rad/gap-rad.g"

python3 - "$H" <<'PYEOF'
import sys, os
H = sys.argv[1]
cube_head = """HIDDEN CHECK

&MESH
  mesh_file = 'cube-hex.g'
/

&OUTPUTS
  output_t = 0.0, 1.0e-3
  output_dt = 1.0
/

&PHYSICS
  heat_transport = .true.
  fluid_flow = .false.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/

&NUMERICS
  dt_init = 1.0d-5
  dt_min  = 1.0d-7
  dt_grow = 10.0
  dt_max  = 100.0
/

&DS_BOUNDARY_CONDITION
  name = 'insulated'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1, 2, 3, 4, 5, 6
  data_constant = 0.0
/

&MATERIAL
  material_number = 1
  material_name = 'stuff'
  density = 1.0
  material_feature = 'background'
/

&PHASE
  name = 'stuff'
  property_name(1) = 'density',       property_constant(1) = 4.0
  property_name(2) = 'specific heat', property_constant(2) = 0.5
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
/

&MATERIAL_SYSTEM
  name = 'stuff'
  phases = 'stuff'
/
"""
def body(extra):
    return "\n&BODY\n  surface_name = 'from mesh file'\n  mesh_material_number = 1\n  material_number = 1\n" + extra + "/\n"
f3 = """
&FUNCTION
  name = 'T-3d'
  type = 'polynomial'
  poly_coefficients   = 2.0, 3.0, -1.5, 0.75
  poly_exponents(:,1) = 0, 0, 0
  poly_exponents(:,2) = 1, 0, 0
  poly_exponents(:,3) = 0, 2, 0
  poly_exponents(:,4) = 1, 1, 1
/
"""
fref = """
&FUNCTION
  name = 'T z shifted'
  type = 'polynomial'
  poly_coefficients   = 10.0, 4.0, -2.0
  poly_exponents(:,1) = 0, 0, 0
  poly_exponents(:,2) = 0, 0, 1
  poly_exponents(:,3) = 0, 0, 2
  poly_refvars = 0.0, 0.0, 0.5
/
"""
decks = {
  'h3d':     cube_head + body("  temperature_function = 'T-3d'\n") + f3,
  'hrefv':   cube_head + body("  temperature_function = 'T z shifted'\n") + fref,
  'hconst':  cube_head + body("  temperature = 2.75\n"),
  'eboth':   cube_head + body("  temperature = 1.0\n  temperature_function = 'T-3d'\n") + f3,
  'eneither':cube_head + body(""),
  'eunknown':cube_head + body("  temperature_function = 'no-such-function'\n") + f3,
  'etg':     cube_head + body("  temperature = 1.0\n  tg_z_constants = 0.1, 0.0, 0.0\n"),
}
two = """TWO BODY HIDDEN CHECK

&MESH
  mesh_file = 'gap-rad.g'
  mesh_file_format = 'ExodusII'
/

&OUTPUTS
  output_t = 0.0, 1.0e-4
  output_dt = 1.0
/

&PHYSICS
  heat_transport = .true.
  fluid_flow = .false.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'hypre_amg'
/

&NUMERICS
  dt_init = 1.0d-5
  dt_min  = 1.0d-7
  dt_grow = 10.0
  dt_max  = 100.0
/

&DS_BOUNDARY_CONDITION
  name = 'all'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1
  data_constant = 0.0
/

&FUNCTION
  name = 'rightT'
  type = 'polynomial'
  poly_coefficients   = 4.0, -2.0, 1.5
  poly_exponents(:,1) = 0, 0, 0
  poly_exponents(:,2) = 1, 0, 0
  poly_exponents(:,3) = 3, 0, 0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 2
  material_number = 2
  temperature_function = 'rightT'
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  temperature = 3.25
/

&MATERIAL
  material_number = 1
  material_name = 'm1'
  material_feature = 'background'
  density = 1.0
  immobile = .true.
/

&PHASE
  name = 'm1'
  property_name(1) = 'density',       property_constant(1) = 2.0
  property_name(2) = 'specific heat', property_constant(2) = 1.5
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
/

&MATERIAL_SYSTEM
  name = 'm1'
  phases = 'm1'
/

&MATERIAL
  material_number = 2
  material_name = 'm2'
  density = 1.0
  immobile = .true.
/

&PHASE
  name = 'm2'
  property_name(1) = 'density',       property_constant(1) = 3.0
  property_name(2) = 'specific heat', property_constant(2) = 0.5
  property_name(3) = 'conductivity',  property_constant(3) = 1.0
/

&MATERIAL_SYSTEM
  name = 'm2'
  phases = 'm2'
/
"""
decks['htwo'] = two
for k, s in decks.items():
    os.makedirs(os.path.join(H, k), exist_ok=True)
    open(os.path.join(H, k, k + '.inp'), 'w').write(s)
PYEOF

for k in h3d hrefv hconst htwo eboth eneither eunknown etg; do
  case $k in htwo) cp "$H/gap-rad.g" "$H/$k/";; *) cp "$H/cube-hex.g" "$H/$k/";; esac
done

check_initial() { # case -> python expected-field check on cycle-0 output
  local k="$1"
  python3 - "$H/$k/${k}_output/$k.h5" "$k" <<'PYEOF'
import sys
import numpy as np, h5py
h5, k = sys.argv[1:3]
f = h5py.File(h5, 'r')
sd = f['Simulations/MAIN/Series Data']
keys = sorted(sd.keys(), key=lambda s: int(s.split()[-1]))
s = sd[keys[0]]
if int(s.attrs['cycle'][0]) != 0:
    print('  first output is not cycle 0'); sys.exit(1)
c = s['CENTROID'][()]; T = s['Z_TEMP'][()]; H = s['Z_ENTHALPY'][()]
x, y, z = c[:, 0], c[:, 1], c[:, 2]
if k == 'h3d':
    Te = 2.0 + 3.0*x - 1.5*y**2 + 0.75*x*y*z; He = 0.5*Te
elif k == 'hrefv':
    Te = 10.0 + 4.0*(z - 0.5) - 2.0*(z - 0.5)**2; He = 0.5*Te
elif k == 'hconst':
    Te = np.full_like(x, 2.75); He = 0.5*Te
elif k == 'htwo':
    Te = np.where(x > 0, 4.0 - 2.0*x + 1.5*x**3, 3.25)
    He = np.where(x > 0, 0.5, 1.5) * Te
eT = np.max(np.abs(T - Te)); eH = np.max(np.abs(H - He))
print('  %s: %d cells, initial T err %.3e, H err %.3e (tol 1e-9)' % (k, len(x), eT, eH))
sys.exit(0 if (eT <= 1e-9 and eH <= 1e-9) else 1)
PYEOF
}

for k in h3d hrefv hconst htwo; do
  run_deck "$H/$k" "$k"; rc=$?
  if [[ $rc -ne 0 ]]; then echo "VERIFY[$k]: run failed rc=$rc"; tail -n 10 "$H/$k/run.log"; FAILS=$((FAILS+1)); continue; fi
  if check_initial "$k"; then echo "VERIFY[$k]: ok"; else echo "VERIFY[$k]: wrong initial temperature/enthalpy"; FAILS=$((FAILS+1)); fi
done

for k in eboth eneither eunknown etg; do
  run_deck "$H/$k" "$k"; rc=$?
  if [[ $rc -eq 0 ]]; then
    echo "VERIFY[$k]: input should have been rejected with a fatal error, but run exited 0"; FAILS=$((FAILS+1))
  else
    echo "VERIFY[$k]: rejected as required (rc=$rc)"
  fi
done

if [[ $FAILS -ne 0 ]]; then
  echo "VERIFY: $FAILS check(s) failed"
  echo FAIL
  exit 1
fi
echo "VERIFY: all checks passed"
echo PASS
exit 0
