#!/bin/bash
# Hidden verifier: parallel void-face masking in the flow face-to-cell interpolation.
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas tree at $SRC"

TREE="$SCRATCH/src"; BUILD="$SCRATCH/build"; INST="$SCRATCH/install"; FAKE="$SCRATCH/fake"; DATA="$SCRATCH/data"
mkdir -p "$TREE" "$BUILD" "$INST" "$FAKE" "$DATA"
rsync -a --exclude .git --exclude 'build*/' "$SRC/" "$TREE/"

# ---- build-compatibility shims (applied to the scratch copy only) ----
cat > "$SCRATCH/compat.py" <<'PYEOF'
#!/usr/bin/env python3
# Apply build-compatibility shims to a scratch copy of a 2019-vintage Truchas
# tree so it configures and builds against the container's modern TPL stack
# (HDF5 1.14, Exodus 8.25, petaca 25.06, HYPRE 2.31, gfortran 11, Python 3).
# None of these touch the flow discretization.
import os, re, stat, sys

src = sys.argv[1]
fake = sys.argv[2]

def rd(p):
    with open(os.path.join(src, p)) as f:
        return f.read()

def wr(p, s):
    with open(os.path.join(src, p), 'w') as f:
        f.write(s)

def sub(p, old, new, count=0, regex=False):
    full = os.path.join(src, p)
    if not os.path.exists(full):
        print('compat: missing %s' % p)
        return
    s = rd(p)
    if regex:
        s2 = re.sub(old, new, s, count=count, flags=re.M)
    else:
        s2 = s.replace(old, new) if count == 0 else s.replace(old, new, count)
    if s2 == s:
        print('compat: pattern not applied in %s' % p)
    wr(p, s2)

# --- fake helper files -------------------------------------------------------
for d in ('include', 'bin', 'swiglib', 'exo'):
    os.makedirs(os.path.join(fake, d), exist_ok=True)
open(os.path.join(fake, 'include', 'Python.h'), 'w').close()
open(os.path.join(fake, 'swiglib', 'swig.swg'), 'w').close()
swig = os.path.join(fake, 'bin', 'swig')
with open(swig, 'w') as f:
    f.write('#!/bin/sh\ncase "$1" in\n  -swiglib) echo %s/swiglib ;;\n'
            '  *) echo; echo "SWIG Version 2.0.12" ;;\nesac\n' % fake)
os.chmod(swig, 0o755)
with open(os.path.join(fake, 'exo', 'exodusII.h'), 'w') as f:
    f.write('#if 0\n#define EX_API_VERS_NODOT 825\n#endif\n'
            '#include "/opt/truchas-tpl/include/exodusII.h"\n')

# --- compiler config expected by configure-truchas.sh -------------------------
cfg = """set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "" FORCE)
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/python3.10/config-3.10-x86_64-linux-gnu/libpython3.10.so CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR {fake}/include CACHE PATH "")
set(SWIG_EXECUTABLE {fake}/bin/swig CACHE FILEPATH "")
set(ENABLE_Python OFF CACHE BOOL "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS {fake}/include CACHE PATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_INCLUDE_DIR {fake}/exo CACHE PATH "")
""".format(fake=fake)
wr('config/linux-gcc.cmake', cfg)

# --- source shims ---------------------------------------------------------------
sub('src/CMakeLists.txt', r'^add_subdirectory\(python\)', '#add_subdirectory(python)', regex=True)

d = 'src/packages/danu/src/'
sub(d + 'dataset.c', r'^ hid_t danu_data_read_int\(', ' herr_t danu_data_read_int(', regex=True)
sub(d + 'dataset.c', r'^hid_t danu_data_read_strings', 'herr_t danu_data_read_strings', regex=True)
sub(d + 'link.c', r'^hid_t danu_link_create_', 'herr_t danu_link_create_', regex=True)
sub(d + 'mesh.c', r'^hid_t mesh_create_coordinates\(', 'herr_t mesh_create_coordinates(', regex=True)
sub(d + 'mesh.c', r'^herr_t mesh_create_connectivity\(', 'hid_t mesh_create_connectivity(', regex=True)

sub('src/truchas/flow/algebraic_turb_model_type.F90',
    r"(call params%get\('cmu', this%cmu, )(0\.05_r8\))", r"\1default=\2", regex=True)
sub('src/truchas/flow/algebraic_turb_model_type.F90',
    r"(call params%get\('ke fraction', this%ke_fraction, )(0\.1_r8\))", r"\1default=\2", regex=True)

p = 'src/truchas/flow/turbulence_models.F90'
if 'compat_errmsg' not in rd(p):
  sub(p, "    character(:), allocatable :: model\n",
       "    character(:), allocatable :: model, compat_errmsg\n", count=1)
  sub(p, "call pp%get('type', model, stat=stat)",
       "call pp%get('type', model, stat=stat, errmsg=compat_errmsg)")

p = 'src/truchas/distributed_mesh/mesh_manager.F90'
s = rd(p)
if 'compat_box' in s:
    s = None
if s is not None:
  s = s.replace("call plist%set ('mesh', any_mesh(smesh))",
                "compat_box%mesh => smesh\n          call plist%set ('mesh', compat_box)")
  s = s.replace("call plist%set ('mesh', any_mesh(umesh))",
                "compat_box%mesh => umesh\n          call plist%set ('mesh', compat_box)")
  s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', compat_box)")
  s = s.replace("    type(parameter_list_iterator) :: piter\n    type(unstr_mesh), pointer :: umesh",
                "    type(parameter_list_iterator) :: piter\n    type(any_mesh) :: compat_box\n    type(unstr_mesh), pointer :: umesh", 1)
  s = re.sub(r"(subroutine read_truchas_mesh_namelists.*?type\(parameter_list\), pointer :: plist\n)",
             r"\1    type(any_mesh) :: compat_box\n", s, count=1, flags=re.S)
  wr(p, s)

p = 'src/truchas/mesh_functions/bndry_face_func_type.F90'
if 'compat_i' not in rd(p):
 sub(p, """    allocate(this%farray(size(ftmp)+1))
    this%farray(:size(ftmp)) = ftmp
    this%farray(size(ftmp)+1)%f = f
""", """    allocate(this%farray(size(ftmp)+1))
    do compat_i = 1, size(ftmp)
      call move_alloc(ftmp(compat_i)%f, this%farray(compat_i)%f)
    end do
    allocate(this%farray(size(ftmp)+1)%f, source=f)
""")
 sub(p, "    type(scalar_func_box), allocatable :: ftmp(:)\n",
       "    type(scalar_func_box), allocatable :: ftmp(:)\n    integer :: compat_i\n", count=1)

if 'HYPRE_Initialized' not in rd('src/truchas/solver/hypre_ext.c'):
 sub('src/truchas/solver/hypre_ext.c',
    "  int ierr;\n  ierr = HYPRE_IJMatrixCreate(",
    "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(", count=1)
print('compat: done')
PYEOF
python3 "$SCRATCH/compat.py" "$TREE" "$FAKE"

# ---- reference data (input deck, mesh, golden output) ----
base64 -d > "$SCRATCH/data.tgz" <<'B64EOF'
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
Va8NQVuCNgVtC+ov9BtAG4G2Ap894zlhtCFoS9CmoG1BXYfn49FGoK3AswD4HB9tCNoStCloW1Av
ot8B2gi0FXhOAM8Vow1BW4I2BW0L6lA8X482Am0FPrvGdTfaELQlaFPQtqC+Rb8FtBFoK/DZN55D
RhuCtgRtCtoW1M14hgNtBNoKPIuA55PRhgS4dJuCtgX7Mvo9ZLl0W4HnFPDcMtoQtCVoU9C2YH/H
8/1oI9BW4LNzPM+MNgRtCdoUtC04JtA2oI1AW4HP3vGcM9oQtCVoU9C24Lhh3z/28WNfPpQZyoP9
9tiHkX0V2SeRfQ/Zx5B9UdmnUvpPsq8k+3SirUCbgbYDbQjaErQp7LPJvrfsQ8q+tuwzyr617MPK
vr7ss8q+veyjih0ObQTaCrQZaDvQhqAtQZvCvsRoG9BGoK1Am4G2A20I2hK0Kaku3cagbUAbgbYC
bQbaDrQhaEvQpqBtQRuDtgFtBNoKtBloO9CGoC1Bm4K2BW0M2ga0EWgr0Gag7UAbgrYEbQo9s/Da
BrQRaCvQZqDtQBuCtgRtCtoWtDFoG9BGoK1Am4G2A20I2hK0KWhb0MagbUAbgbYCbQbaDrQhaEvQ
pqBtQRuDtgFtxGCXbjPQdqANQVuCNgVtC9oYtA1oI9BWoM1A24E2BG0J2hS0LWhj0DagjUBbgTYD
bQfaELQlaFPQtqCNQduANgJtBdqMCJduQ9CWoE1B24I2Bm0D2gi0FWgz0HagDUFbgjYFbQvqP/Tl
RBuBtgJtBtoOtCE4JnD84FjDcelxos/odqITneg35nSiE123vh/+U+Ottl9OdOI/OeZyohMV7sxA
cFIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIn
dVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVIn
dVIndVIndVIndVIndVIndVIndVIndVIndVIndVIndVInddKbT136t2nxu7P4TVn8Xix+CzbcpX/D
Fb9Rid+fxG9L4ncjp7r07z3itxzxO434DUb8viJ+OxG/iwi/u+63qrSbjbdaPk76305d+neM8RvF
+P1h/LYwfjcYvwmM3/vNcOnf6cVv8OL3dfHbufzNdPxWLX6HFr8xi9+PxW/D4ndf/8g33pzx4aT/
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
ikOrtk3qNfamzeo0DMe0TqNm9Wo0CG+p81s0rkv3b9SsSeP6tc3ftailp3qPq9uuQ2TbFpHdmM/3
5/74Px4GO/h/Ff5mfy/5Dv6fjc/u9382fwd/a/HZ/f7P5u/gby0+u9//2fwd/K3FZ/f7P5u/g7+1
+Ox+/2fzd/D/LHx2wcH/O/CDRfpfw2f3uxvN11/+Dv7fhc/udzear7/8HfytxWf3uxvN11/+Dv5/
G5/d7240X3/5/9fw2f3uRvP1l//N4rP73Y3m6y9/B/+/ib/R8Efzd/A3hs/udzearz/8zeb/T8Nn
FwaL9L+Cv9HwR/N38DeGz+53N5rvn8Xf6O8c/D8Df6Phj+b//4XP7nc3mu//Wv43i7/R3zn4W4uX
v/uv42+W/k/L/9+Kz+73/2v47MJflf+N0m82fwf/9+D9/e6vyv9m8f5+l11+N5r/zeL9/e6vwv/d
5bnZ/P8ufHbhz+Z/s/jswp/Nf7Af+o3md6P4G6Vnd7/s+H91/g7+r8VnF25V/v7y8Yf/p+Xv4P8d
+Jul/9H8bxR/s/n/f+H9/e6vyv/fjvf3u+zyu9H8bxbv73d/Vf5/Fz678Gfz/7fjswv+8veXjz/8
jeafXfCXv798/ir8P608N4v3F/7p5blZ+mA/9L8K/3fTB/uh/933zY7uL0h8dr//s/nfLD673//Z
/B38rcVn93sH7+AdvIN38A7ewTt4B+/g/w68v985eEv6rXJSJ3VSJ/2vpWU6Vw85/fpG1fGVV2cm
v3tIveJ64jnXq6fV6MCRadNbf63uPtvyjW1XLtxkvvbQZUTH7ye3baHeatp48Y6vFqlur21tcTJH
ujo299PhA4fuV7uXFgsr2vyoWlGraq6X2x5XMXPy5+986Ljf/P5ZwS6HsCdG7KoavesvLr/9PhPe
cC24Z8zpv/0+j74X+fB9aRdU7h+XnQieOOsvup/9Pstb31/88F0XVHyv375ddnDK33afK79k/ZL/
6RN/m9zSmx898cGKc6rUr/3OlRky+2+7z5aeB37tlLHnbxon36rtD9ybPqj+N6p5h29eeCL/a3/b
fbYcanZ27JKv/ubx/q1qXj7lg6eWnVfHjlQu0q5f33+JfnGCE5zgBCc4wQlOcIITnOAEJzjhz4X/
x+8N/XyrvwuT+5rf1ekRF9WuW0x/+V0YlkfVbL6HprlcPq//xHdzclIexf9e+eSzyifIt3xaNK4b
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
ma0txo006BVGf3vluXzrVFZ45JBSD/Yx6rU7/JmXj9dfp7THv/e8kLepgT+1JXPuTxfXqiWD2u1/
s9lgg77+lfS6/XKvVfNfW5S7S85RBr3G8NfDNl5Zo+5a2r7KprpjDfqO/X16X8qxWn1ecn+RLpsm
GPRl3//22dmvlqoTT1999WpX83svy4s9Uv2ejgvVVxX6Tus6cJpBv/1E99kvnZuh2roXrjt0ZLpB
v3T2gfKrQt9Sw87es6PhizMMetE49WbukPVqzLL3GmXVG2bU94f5zz19adp6la97nT1PjHAb9Mml
7x32bqv1ant8UOOcr79h5KPG9/3xo9br1M5OPxSZ+Ol4gz78QGq7Np+kKm3sRx0/72qW89k77j/f
Nt9n6useBT5/tJ35/ZfNmRVL3fn2chX66Edb80/5yOw/KyM7D5ryqao04Nfqi8/NN+hrc/8yeEin
WepAYv75L9ZYaJan1rYRH7R5W/X9fFGv51aa9B5Lqr4y5+0N6sEruRqceGK0Ua+lH44am6PURtXt
u15fVHY/aeAzpo5pPvr8BjVt2ek796e+b9BfWpJ44vzZ9apFYqtBdz5lyjk2cX3pj0quU5fzHVrx
cWmz/Jcfq3/7wmkp6rv+NQtffNUsT7f3th18dflKdef7vz79ZAdz//bwihkngpstVkuLzUmrP2ep
Qf/lwft/rDVijho8yFO+VL/lBj1mdJUjeZ57V+1O9fxYMWCFQb8t/div0Xs2qefLHHm24G5zPVJ8
wDsJ+09tVmGr27468Pcogz79Slj1gLTNSktY9FOjDLN/FqlSZEDE+E3qWGqb6G+KzzHoD5crWXpT
/w3q+7Etg0JzfGrQI9vtLnff5rXq8jc1X3xplVn+ke2KL7h8JFltLdTjvgtQb6YfHBc7cOe6papM
wyqjvzmVbNDn3Ze7wcm3PlJ7rjwR8O2QFINerVHL6Ijj76kiC5PTD9RINehdei2IXlU9TZWbpWXe
d2SGUa8VLfss+P27rWrMwcOdHn71FYO++rkThWdc2KpyNzj9RdUDE418Cuzsk3/xsDT1QOLtvcqU
/MSgz2pwOneDOzarz1a/WzXnB8sM+sQjScVdhTaopOMno2c3N8v/yL1titWKSFVdxs3N9/YHZjlz
BDZsPvLyCpVv2gurzr61zqBXnTgqcV/GAlU/Y8SxsU9tMOjb2k4LrlN1rKq97pfHSl4w6X3b31bu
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
B64EOF
tar xzf "$SCRATCH/data.tgz" -C "$DATA"

export TRUCHAS_SOURCE_DIR="$TREE" TRUCHAS_BUILD_DIR="$BUILD" TRUCHAS_INSTALL_DIR="$INST" TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
built=0
for attempt in 1 2 3 4 5; do
  if /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build.log" 2>&1 \
     && /opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$SCRATCH/build.log" 2>&1; then built=1; break; fi
done
[[ $built == 1 ]] || { grep -E "error|Error" -A4 "$SCRATCH/build.log" | head -60; fail "build failed"; }

EXE=""
for c in "$BUILD"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"

cat > "$SCRATCH/compare.py" <<'PYEOF'
import sys
import numpy as np
import h5py
test, gold = sys.argv[1], sys.argv[2]
t = h5py.File(test, 'r'); g = h5py.File(gold, 'r')
S = 'Simulations/MAIN/Series Data/'
N = 'Simulations/MAIN/Non-series Data/CELLMAP'
pt = np.argsort(t[N][()]); pg = np.argsort(g[N][()])
ok = True
checks = [('Series 1', 'VOF', 1e-10), ('Series 1', 'Z_P', 1e-8),
          ('Series 2', 'VOF', 1e-10), ('Series 2', 'Z_P', 1e-10), ('Series 2', 'Z_VC', 1e-10)]
for s, v, tol in checks:
    try:
        a = t[S + s + '/' + v][()][pt]; b = g[S + s + '/' + v][()][pg]
    except KeyError as e:
        print('missing %s/%s' % (s, v)); ok = False; continue
    if a.shape != b.shape:
        print('%s %s shape mismatch' % (s, v)); ok = False; continue
    err = float(np.max(np.abs(a - b)))
    good = err <= tol
    ok &= good
    print('%s %-5s max err %.3e (tol %.1e) %s' % (s, v, err, tol, 'ok' if good else 'BAD'))
sys.exit(0 if ok else 1)
PYEOF

run_case() {
  local np=$1 dir="$SCRATCH/run-np$1"
  mkdir -p "$dir"; cp "$DATA/free-surf-flow-4.inp" "$DATA/mesh1.g" "$dir/"
  ( cd "$dir" && ulimit -c 0 && timeout 600 mpirun --allow-run-as-root --oversubscribe -np "$np" "$EXE" free-surf-flow-4.inp > run.log 2>&1 ) \
    || { grep -v "HDF5-DIAG\|#000\|major:\|minor:" "$dir/run.log" | tail -20; fail "simulation failed on $np ranks"; }
  [[ -f "$dir/free-surf-flow-4_output/free-surf-flow-4.h5" ]] || fail "no output on $np ranks"
  echo "== free-surf-flow-4 on $np rank(s)"
  python3 "$SCRATCH/compare.py" "$dir/free-surf-flow-4_output/free-surf-flow-4.h5" "$DATA/golden.h5" \
    || fail "results on $np ranks deviate from reference"
}

run_case 1
run_case 4
run_case 3

n_enabled=$(ctest --test-dir "$BUILD" -N -R '^free-surf-flow-4$' -LE NOT_WORKING 2>/dev/null | sed -n 's/^Total Tests: *//p')
[[ "${n_enabled:-0}" == 1 ]] || fail "free-surf-flow-4 is not registered as a working (non-NOT_WORKING) test"

echo PASS
