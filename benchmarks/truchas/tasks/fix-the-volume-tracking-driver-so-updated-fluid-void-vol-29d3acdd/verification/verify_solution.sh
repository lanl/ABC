#!/bin/bash
# Hidden verifier: volume tracker write-back of fluid volume fractions into
# legacy material state when non-fluid (solid) materials are present.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[ -d "$SRC/truchas" ] && [ -f "$SRC/truchas/CMakeLists.txt" ] && SRC="$SRC/truchas"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 OMPI_MCA_rmaps_base_oversubscribe=1

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[ -f "$SRC/CMakeLists.txt" ] || fail "no Truchas source tree at $SRC"

# ---------------------------------------------------------------------------
# Build helper: copies the tree, applies toolchain-compatibility shims that are
# unrelated to volume tracking (modern HDF5/Exodus/petaca/hypre/python), and
# builds the truchas executable.
# ---------------------------------------------------------------------------
cat > "$SCRATCH/legacy_build.sh" <<'EOLB'
#!/bin/bash
# Usage: legacy_build.sh <truchas-src-tree> <workdir>
# Copies the tree into <workdir>/src, applies toolchain-compatibility fixes
# (none touching volume tracking), builds a compatible petaca, configures and
# builds the truchas executable. Prints path of executable on last line.
set -euo pipefail
ORIG="$1"; W="$2"
mkdir -p "$W"
rm -rf "$W/src"
mkdir -p "$W/src"
tar -C "$ORIG" --exclude=.git -cf - . | tar -C "$W/src" -xf -
S="$W/src"
C="$W/compat"; mkdir -p "$C"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$C/libhdf5.so"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$C/libhdf5_hl.so"
cat > "$C/h5pcc" <<EOT
#!/bin/sh
if [ "\$1" = "-showconfig" ]; then echo "Parallel HDF5: yes"; echo "HDF5 Version: 1.14.4.2"; exit 0; fi
if [ "\$1" = "-show" ]; then echo "mpicc -I/opt/truchas-tpl/include -L$C -lhdf5_hl -lhdf5"; exit 0; fi
exec mpicc -I/opt/truchas-tpl/include "\$@" -L$C -Wl,-rpath,/opt/truchas-tpl/lib -lhdf5_hl -lhdf5
EOT
chmod +x "$C/h5pcc"

# petaca with legacy argument order for parameter_list%get (default before stat/errmsg)
P="$W/petaca"
if [ ! -f "$P/inst/lib/libpetaca.so" ]; then
  rm -rf "$P"; mkdir -p "$P"
  cp -r /opt/build/truchas-tpl/petaca/src/petaca "$P/src"
  sed -i 's/stat, errmsg, default)/default, stat, errmsg)/' "$P/src/src/parameter_list_type.F90"
  sed -i 's/\$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>//' "$P/src/CMakeLists.txt"
  cmake -S "$P/src" -B "$P/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
    -DYAJL_INCLUDE_DIR=/opt/truchas-tpl/include -DYAJL_LIBRARY=/opt/truchas-tpl/lib/libyajl.so \
    -DCMAKE_INSTALL_PREFIX="$P/inst" -DBUILD_SHARED_LIBS=ON >/dev/null
  ninja -C "$P/build" install >/dev/null
fi

cat > "$S/config/linux-gcc.cmake" <<EOT
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "")
set(PYTHON_LIBRARIES /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE STRING "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/lib/python3/dist-packages/numpy/core/include CACHE STRING "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(HDF5_C_COMPILER_EXECUTABLE $C/h5pcc CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(PETACA_LIBRARY $P/inst/lib/libpetaca.so CACHE FILEPATH "")
EOT

python3 - "$S" <<'EOPY'
import sys, re, os
S = sys.argv[1]
def edit(rel, pairs, required=True):
    p = os.path.join(S, rel)
    s = open(p).read()
    for a, b in pairs:
        if a in s:
            s = s.replace(a, b)
    open(p, 'w').write(s)
edit('cmake/Modules/FindExodus.cmake', [
    ('find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)'),
    ('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')])
edit('cmake/Modules/FindNumPy.cmake', [
    ('print numpy.get_include()', 'print(numpy.get_include())'),
    ('print numpy.__version__', 'print(numpy.__version__)')])
edit('CMakeLists.txt', [
    ('if(NOT SWIG_FOUND)\n  message(FATAL_ERROR "Could NOT find a suitable swig executable")',
     'if(FALSE)\n  message(FATAL_ERROR "Could NOT find a suitable swig executable")'),
    ('\nadd_subdirectory(test)', '\n#add_subdirectory(test)')])
edit('src/CMakeLists.txt', [
    ('\nadd_subdirectory(tools)', '\n#add_subdirectory(tools)'),
    ('\nadd_subdirectory(python)', '\n#add_subdirectory(python)')])
edit('src/packages/danu/CMakeLists.txt', [('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)')])
# danu: herr_t/hid_t mismatches with its own headers under 64-bit hid_t
p = os.path.join(S, 'src/packages/danu/src/link.c'); s = open(p).read()
s = re.sub(r'^hid_t danu_link_create_', 'herr_t danu_link_create_', s, flags=re.M); open(p,'w').write(s)
p = os.path.join(S, 'src/packages/danu/src/dataset.c'); s = open(p).read()
s = re.sub(r'^(\s*)hid_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(', r'\1herr_t \2(', s, flags=re.M); open(p,'w').write(s)
p = os.path.join(S, 'src/packages/danu/src/mesh.c'); s = open(p).read()
s = re.sub(r'^hid_t mesh_create_coordinates\(', 'herr_t mesh_create_coordinates(', s, flags=re.M)
s = re.sub(r'^herr_t mesh_create_connectivity\(', 'hid_t mesh_create_connectivity(', s, flags=re.M); open(p,'w').write(s)
# gfortran-11 ICE on any_mesh structure constructors
p = os.path.join(S, 'src/truchas/distributed_mesh/mesh_manager.F90'); s = open(p).read()
if 'type(any_mesh) :: am_compat' not in s:
    s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: am_compat\n", 1)
s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "am_compat%mesh => smesh\n          call plist%set ('mesh', am_compat)")
s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "am_compat%mesh => umesh\n          call plist%set ('mesh', am_compat)")
s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', any_mesh(null()))")
open(p,'w').write(s)
# modern hypre requires HYPRE_Initialize
p = os.path.join(S, 'src/truchas/solver/hypre_ext.c'); s = open(p).read()
if 'HYPRE_Initialized()' not in s:
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD')
open(p,'w').write(s)
EOPY

B="$W/build"
export TRUCHAS_SOURCE_DIR="$S" TRUCHAS_BUILD_DIR="$B" TRUCHAS_INSTALL_DIR="$W/install"
/opt/truchas-tools/configure-truchas.sh Release > "$W/configure.log" 2>&1
ok=0
for i in 1 2 3 4 5 6; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe -- -k 0 > "$W/build.log" 2>&1; then ok=1; break; fi
done
[ $ok = 1 ] || { tail -40 "$W/build.log" >&2; exit 1; }
ls "$B"/src/truchas/t-* | head -1
EOLB
chmod +x "$SCRATCH/legacy_build.sh"

echo "verify: building truchas from $SRC"
if ! EXE=$("$SCRATCH/legacy_build.sh" "$SRC" "$SCRATCH/w" | tail -1); then
  tail -60 "$SCRATCH/w/build.log" 2>/dev/null || true
  fail "build failed"
fi
[ -x "$EXE" ] || fail "truchas executable not found"
echo "verify: executable $EXE"

# ---------------------------------------------------------------------------
# Test problem: 31x31x1 unit-cell mesh; every cell 1/4 solid ("wall"),
# remaining volume shared by two fluids (water/oil) with an oblique planar
# interface, advected by a prescribed uniform velocity (6,0,0) to t=1.
# ---------------------------------------------------------------------------
RUN="$SCRATCH/run"; mkdir -p "$RUN"
base64 -d > "$RUN/mesh2a.gz" <<'EOMESH'
H4sICKhw5moCA21lc2gyYS5nZW4A7b0NvFVF2f6/5h0VX1MzUyMzMzNf8CU1Uys1MzM1NTPzHRVT
JEFTM7MiIyIiIiIiIiIiIiIiIiLUIiMiIyMzMyMzIzMjIyKCc37XzH3PgbNm1tn7AD39/88zfj7j
sO9r7b3X3ut817rumdnrfu0pp8mK/tse7bm+v37AoEuHDL1p4KBrQvyFaH187PqBgwbg3+eg6atv
vPkm30dt0OU3DOBttxs68IYBeIEBg6uu/9ygm2+49KqBN/h/K7+NfzzoxqsGDAlyn/A/Hxtw/QBs
pO7z+0GPL73i+neEjQTajj42ZOBVeP0BQ+m5lUHbibcdOMhvfkR4G/8aO/P7XDp4wE3Qj4hv1nfT
6wzxwRfE97vqao5U1R217fon2/XPbndkst2R2e2OSrY7Krvd0fj63t9tu6P9Zvv1ibF3Xn7pTQOu
7PqO+vrvG22HywcPvPSWATcNGXjjoPg9iZOXHbTW6w3xva6+/sbLh+LIXzr4xoGDhl76rhtvugr7
cfsAPtaCv7/trh54/YAobKb59pwbLr914A3+e8ffxKX447hm6LWbb9PP7yNe/Jij8Edy+dCbh2ym
hf0ZOnDo9fy6/m/zoCtvvmLg0INuGDDk2v6XH3rNgEEvPb7f4ccddkT/w/offsSxx/c7ov/xRx13
/BHhoO0Qv9PwN/iua2/kFxL8HvE/G//oKnnvcP95BlyxaWc2+5zxP73p+X2W+f9h+8E33Tj4iM22
7Rvfh1nw+65ef0ry/OX+/YYMSd5vu9r77c7br/D/w/abv992bbxffP4q/3mvvBFH8tau97Ldv4uT
+Z99NnRte1urbU/ftO3trbYdvoG/M7+rQ3hf+/C5IP7nYwfQP5ds4M+8+fbbZbafTv/8kf+b2t7v
S9czSDeZ51zFz1ni3+PKGwcNGnDl0CNY257/huJ3u50/H1069LbBm/09mtNPvfDYTcfp1n70z6WH
hM/ot6czSGRx82N6B31TrzkzfL5N55+etvX7ueNVA4cMvfTqy68c2nV6ovNh9+9brSTltadsti/9
edud8q//ugM225dW206u70v/Tfuyc35fTt9ns305krfdJf/6b9iw2b602PbMW+v7cuSmfdk1vy9n
rtlsX47ibXfLv/7ZKzbblxbbnnN2fV+O2rQvz8nvyznLNtuXo3nb3bu//n50DhLnz9xsX1psO2Ru
fV+O3rQve3Tfl9UEqPj4Qv+3T9cR8Ez8eG725L/5qsbQMPrX+zZ0fYYbLh/M7+G679fOdN6T77/L
/42Hbf1Fq+X2Hx8WroPwCLXtbfftGT85efhm16CmJvlz+fcw9x5GT23sX17rD+kM/3X1PW8vEr37
8zf2Wu/++rJBF13btfo8Te+/tXrT90Pxjq6+af9bfb8961v++Xuni638/kSvv592//62Vt/Szx//
Lnv+/Btb/H1s3OLj2zs+q3tf1lYvuRcNfbvPVy2fdzDvd/ftdK1v/b7516l62Yva67Tevml/23sd
UfueZC/ft963fv5La/1BvJ8v5dfJ9/XnqRZ6vW+1nWp83e771+7ryS3cP9n25+h5v+qfZ0u/l6bX
bdI39fn9q+59Sa0/kLeLfVO8rve2P5DP73ld1PomvdXrb/n+bdnriF5/np6/h/b3r93jVn/+i1v0
B/D+vZj3v9V2B/D79Lzdhtrrbvv3b/X63bfr3GavG/ezt58vfi/t7e+2e/8XZXtV6yX3omH7Vr2s
PdYN8aZeNDwWLd6n3f3Z2ueLFvvZ7uvpLdyfpu9LNhzPTdu/sK1etHhc3duP/95i312XDa8rt/D9
W/Wy5f73Y55i397nlL3cD7GF+5vGe/5+2z9O9X6/Wr8vv37s92vYLt+LRn1fzmvq23d/H1l7LBoe
b2jz+fX31V2P9+Xj3r1Pt6t/Lz3v54YW+938/J6/p/a/594ez72zvex6/Dx+Xv1xU9/9dVTD61e1
19vAfWeL99u0Xff9rO9vZ8PnEcl2+e1FL19X1l5vQ4vPsWm7Vt9P/Xts9/vPHw+ZvP6etX4Pft4e
vH978vN67uuvo2t9fbv68+vbVw3b119f1OKi1ssGXbXoRcP7ixbvq1vsd6vvp+l7avf7Sft4HONx
rT9/t2yva73s6nfl14nb1x+314vaY1nrVcN2omH7pveRXc/blbnr/vrp+3bfTvTyfWSL/VYt9l+0
/T32fBzqr18/nptep2+b/Q58Xco/1rVedvU78H7Fvnu8s/Z66eMd+O+3+/Ob96/7dqprv5r2o+f9
1F2v013f2GI/Omr73fpztvq+uve69rk2Nh6nVr1u6BW/v+b34RmpFttvqMWbtpcN+qb3ie+f34/4
fp211xEN+1/1cr+qFq8javvZmXyO/P7L5HP0/H2k+5X/npu21y2+h+qeddm+D/eyK/5Pel9+rLlX
Dc+Lj0XteVXt9Tprr6drr2O7nk/9+obt633V8H4dLZ/ffbum76fV89fXPretfa769p0N+7uh63vs
+XtWtderf9+y4XnVPSuzfR/udVf8t+F1Vzfq+efLBr2q6bvU+j4Nve7aD+rXtXj/vrW4bnisW2zX
t/a6Ve17WVf7fnSLz1H/vO1+T30a9E3v130/qob96Xr+Sfm+D/d9u+L0up01Xdf0jtrryJN6fp/4
/F2436n2+n1avN+6htftm+x//n2b+vZfL78fusXn2Kn2uXWL70m2+J43vV/341Tf/z7J66/L9pp7
26BXJ/F5sra9rm0na9t31nRRe55KXq/7+1S1/bK195FbuL+t3q9q+FyyYX9avV/9c4oW35NsOD7t
7q9tOD7VybrHXpzM/qFRr8fj9vW+3dfPP38D9xsb9M6WfX6/m/qq7dfN78/G2n53NH7ObfU9Nj2/
SY993zZ7zkcadF3rZVfPeVDX8+t90+s3bc/5Um27Tu431nRR20/R5udNn9fz+9T3Y1t9zg3J95n/
vts9Tmm/W7ZXtV509Tw+0tXXdR53qD2uv75o8bjV8+vbVW2+T/15TX27r9Pb/ZC9/B6qFt9ru8ej
fjw3vf6etZ7HCbt6Ht/kXnY93oPfr7uuatvJWryVLmr7I2uPRcPjpl4mn6/759zY1TdtV//cPfdV
Lz/H1n9f+eNQP07147np8+1d63neoOGxSLbvebvm7bs/b2PX8+t9z8/rbDMe90Mm2+W3l8n+9+79
0u8l329s+f3Uv89W30vTdk3P26/W8zxhV79fw3b5XtYeC36dztrrdibbd9+us+H1ZC/3Syav1/2x
SPaz6Xmt3q/7fsnG/ej+uk16R8N+Vm3vT7vH84Vt9aIxzusnGvvuzxctXle0+f7tPq/6H95uW3+e
3n6/vf8cL8r2staLLn1/ft/Yv6jH16kaXkckr9vUd3+fpu1bvY5oeNxqf3r7upvivft+mvZDtv39
5N9PNBzPTc9/cYue1x222E50bcfrDrv6ptdr73Vbv3/T+zU9r/7+rfanHm/1+Xr3vVVtvn9Hre/s
+t639v1fku1lEuf1ww3b13tR61O959eTjfvRPS7a3J+q8fP07nO1+ryy15+n+/uLLfw+2z1O6fu/
tNYfxH9n3eOCe5ls33M8vl5nV999e9H4vPz7b9q/7vvZ9Hqy4X1bvV+r54nadh0tvrd2P59s+L6q
Xn7vsvF7q2//slp/MG93MOcn3eOd/Fgk8e59+vx2+/j8+vv0vH1n7Xn1/ZW1x61fr+l53T9fZ5uf
SyT717vvY2Pyvvn3Fw37u7Hx/V9e6/l3g0nfXe/o6vn3jrXXEV199+fLFu/X0fC4I9m++/vI2nYi
efzyhs/bcy9avK5s+Jzp99T0OfPvKxs+p2jYrvl7ajqOsT+s9P+X+y3+ffwhLX7PenDD7w3j7xAP
avg9WvffqYkt/P3Spt/jbO3vH/Lr1Tett86vx43rqDe2XC/a2/V5cf2Xalg31H2dT58W62N2aVhv
sEvXeoH8fHKM92mYd+zsmv/csvmnTfMxTeP2rcavn9cw3lUfD9uy8ZFNefqW5Veb8p9Wfrlnf9L6
+r21/MffkR/c8LvwVr8nrf+OrfvvktLfseT5kg3r1UUjL6phHV+r9U/19RH1eff8369omE+TLf8e
6+N99XGzVn9P3X2+SPxri+t9m+f3TfcVqJ/P678vbnV+rv8uren4d/99yqbjH9e571pbD75Ddh1u
lawLrZ0Hk3VRtXU2yfmtPu/P+9HV149//bzU8/i7aDk+Vx+3yOdzoqtvcT5oeX+W/PVc9ZL/9Pem
8XeX+d+jycbfJ/XMv26xvlm3yb9uXB9VX3fRM/9VMq9YP/7dx/Grlse/Z/5Vw/VBtH382zv/N98/
ov479S07/lUj//njH32U+B86/4uu9Titzv+t5ltbHf/6uG+r8bv/zPm//ePf8/U//V12e8e/+fdq
9d/b1H4f0uL83+r462T9YH09W6v1NK2Of32erj5f0x7/zce/t+f/PP+idr8g0YL/DTX+m45/tYX8
i4T/eP2v/d5lq/mvr6fsfv1P12P1lv98vrHp+Hfnf0OL4y+S8cBtw3/z/aK29Pr/wlq+3cr/79Hw
O9Pe+T/dkP/W813dtv+r8999nVWz/2/KP7fs+t88nr+l/i/2B9f6vP8TjeM1rY5/u/nfHg2/360f
/9rv7pLfk7Xn/23X+EZ9/XX++Muu9ZXd1+O1m//19vhvmg9s8n8HN4z/bhn/uu38v37fofp9cFrl
/03n//b431g7/huT3/+1Ov6131MkvzuI67/b5b931/90/Ul9HUDv8n+9hce/o/H6nx+/bcW/auBf
JOOt9ftydB9P7Ux+N990/lfZ33vaNq//tub/Oto8/8sa/+k60/z4o2jgX7Xkv+fxQpHMR7Xn/0SL
/H9rx/967/+6H//m+xfUfpddO/6yzeMvG/y/bDl+XT//b5n/21bjf+l87Jbm/03jf035/9Zd/+v8
i8bj3z3/62wc/+l+/u/6fXDy+8j6+b/J/zXlf/X1+HX+t/T6327+3338r/f5f57/+viv3Mb+f9N9
uOr3Ycqf/0Uj/92v/53baPxn0+/8euZfJOf/+u8I6uvAt63/l8n477bhf2vzv+b52Prxr98na49u
fUdyX576fWFq9+loyP/aHf/Vye8n67+zq/8uq/vvbTpr/He0efyb5xd7m/9tGf+9P/4H1u6nGvv2
+N/YdV+7ns//HQ3z57KXx183HH/d9vHvW5un7u7/Olqc/+PvTTa25L++Pri+vvO/c/zFVs//dL/+
y66++/33RHL937XmA7rzLxqu/7J2/Y/3EVlXu39D/ff0smH+RyTX//j7y/r1v/77re6/35Hb6Pwv
Gsb/qm08/1u/n7rsyvt6N//bNP4n2xz/lbXxX9Hi+NfH//s2jP/1bTn/233+J/3dc3vjv3KLx//q
68W7r/eVSf63bcZ/Yv7X0XD8m+b/OhvGf3qb/4kW+Z+o+b/ObZ7/qVre37c279fk/7cu/xPJ+T/P
/6bjX1/nu23Gf+RW+j/Z0v/nx39b5X+iYfxHtRz/yZ//W43/qIbxH9Fm/teR/N512+T/Tdd/2evx
n//M/G/7+V9+/U/VOP5bv19i9/xvQ+1+brJ237A+tfsmrevi/5/Z+8+k9+noefw3XZf4n83/tn7+
t15/KX/9V//x419fX5v3/6J2n9COhvH/pvyvaf5H1/jf2HD8O5Prf/341+d//rPHXzVc/zt6yX/9
+P/n5n/3q/0d5PM/2Tj+Xz/+tftrJver7D7+t1Ny37na/blq/k83HP+m8X/ZMP7fuZXzf72d/+3o
5fh/6/z/oIa6Mz37P9Ew/7ep7936r9T/1e6Dyuf/f9f8X1d/Ur3vfv7/d9e4fz7/Fy3W/zT5/033
ncjP/4lG/1df/1n/neC2yf9lV9+9Hlm1lfM/Iqm30bvjL1rM/3Y0jP/Ev4ONbeb/G2v5v6iN/3c0
zv/U78PT7vHvl73PgdzK/F/Vfqcmt9H6r9brv3se/xMN6z9F4/m/vfW/sub/O2v3zxV83DfEv4Ou
487x2v0YRW3+T9Xuw9bu+v90/C+//lM0jv/1bv33lq//qteXzM//yjbX/6bHv153p17PpCn/j339
/vz1+6Ln1/+l/i/eR7V+P9Wm9V/d5390sv5v1+x9uFrl/+n9XVqN/7aa/+n590Fim/O/tfM/+fnf
DY3z/7vW+vr97vPjf6rX139+XuP9MuM6oPr995rm//lztTn+s63mf8RWjv+LFr//km3+/kdu5fy/
7sr/mo5/9+u/6rr+d78fe0ct/6+f/9d1jf/z82rXf1Xz/03HP+Z/eivn/2Wbv/+RLX7/Jbbx+H/V
y/O/ajH/27z+q/v874ZaHRPV5vy/6epXdhsHrOd/cdzPxL7N+f94X03Nx39Dw/xvZ8vfn3bnX/Xy
/F9t9fj/f2b+v9rK8f+qRf5XtTj/b/36/55//7m1v//4z+X/Lc7/J61s73tp0svj8rg8/v/v48J3
Of7l+JfjX45/Of7l+yjHv3w/5fiX76cc//L9lONfHpfjXx6X418el+NfHpfjXx6X418el+NfHpfj
Xx6X418el+NfHpfjXx6X418el+NfHpfjXx6X418el+NfHpfjXx6X418el+NfHpfjXx6X418el+Nf
HpfjXx7/f+dxO/9dP+DqoT1ucNPAa67tcYsrbhw69MYbethg6I2De96HIbfdcMOAoTfd1tM2t7b6
ILe12uD2dr4OgSbRFJq/K4RBs2gOrQ/HvLYd2vYc89oOaH055rUd0XbimNd2RtuFY17bFW03jnnt
OWi7c8xre6DtyTGvPRdtL4557Xloe3PMa89H24djXtsXbT+Oee0FaP045jV/R4r9OeY1f0eKAzjm
NX9HigM55jV/R4qDOOY1f0eKgznmNX9HikM45jV/R4pDOeY1f0eKwznmtSPQ+nPMa0eiHcUxrx2N
dgzHvPYKtGM55rXj0I7nmNdeiXYCx7z2KrQTOea1k9BO5pjXXo32Go557bVop3DMa6eincYxr70O
7XSOee31aGdwzGtvQDuTY157I9pZHPPam9DO5pjXzkE7l2NeezPaeRzz2vloF3DMa29Bu5BjXnsr
2kUc89rb0C7mmNfejnYJx7x2KdplHPPa5R5cjnntSrSrOOa1AWhXc8xr16BdyzGvDUS7jmNee4c/
lXDMa/58MIhjXrsRbTDHvPZOf2bhmNeG+PMEx7x2M9otHPPau/gUcAtrtzHQt7L2brQ7OOa196Dd
yTGvvRftrgzP70N7P9oH0IZleB7G2gfR7s7wfDdrH0IbnuF5OGsfRhuR4XkEax9BG5nheSRrH0Ub
leF5FGsfQxud4Xk0ax9HG5PheQxrn0Abm+F5LGufRBuX4Xkca59CG5/heTxrn0abkOF5AmufQZuY
4Xkia59Fm5TheRJrn0ObnOF5MmufR5uS4XkKa19Am5rheSprX0SbluF5GmtfQpue4Xk6a19Gm5Hh
eQZrX0GbmeF5JmtfRZuV4XkWa19Dm53heTZrX0ebk+F5DmvfQJub4Xkua99Em5fheR5r30Kbn+F5
PmvfRluQ4XkBa99BW5jheSFr30VblOF5EWv3oN2b4fk+tO+hfR9tcYbnxaz9AO3+DM/3s/ZDtCUZ
npew9iO0pRmel7L2Y7RlGZ6XsfYTtAcyPD/A2k/Rlmd4Xs7az9AezPD8IGs/R1uR4XkFa79AeyjD
80Os/RLt4QzPD7P2K7RHMjw/wtqv0R7N8Pwoa79BeyzD82Os/RZtZYbnlaz9Du3xDM+Ps/Z7tCcy
PD/B2h/Qnszw/CRrf0RbleF5FWt/Qnsqw/NTrP0Z7ekMz0+z9he0ZzI8P8PaX9FWZ3hezdrf0J7N
8Pwsa39HW5PheQ1r/0Bbm+F5LWv/RFuX4Xkda/9CW5/heT1r/0bbkOF5A2sb0ToyPHew1knWvM6z
QFDArwt4cqFTnn0saLjuC5vy7GNBwzVf9El59rGgwdOL7VOefSxo8ASib8qzjwUNnl/slPLsY0GD
ZxC7pDz7WNCQE4jdUp59LGjwFGL3lGcfCxpyBrFnyrOPBQ2eQ+yV8uxjQUNOIfZOefaxoMGTiH1S
nn0saMg5xH4pzz4WNHgW0S/l2ceChpxE7J/y7GNBg6cRB6Q8+1jQkLOIA1OefSxo8DzioJRnHwsa
chpxcMqzjwUNnkgckvLsY0FDziMOTXn2saDBM4nDU559LGjIiUT/lGcfCxo8lTgq5dnHgoacSRyT
8uxjQYPnEsemPPtY0JBTieNTnn0saPBk4oSUZx8LGnIucWLKs48F7SR/O8uUZ4FcTCAnE/Bs4pSU
5xDzGnIycVrKc4h5DZ5OnJ7yHGJeQ84mzkh5DjGvwfOJM1OeQ8xryOnEWSnPIeY1eEJxdspziHkN
OZ84N+U5xLwGzyjOS3kOMa8hJxQXpDyHmNfgKcWFKc8h5jXkjOKilOcQ8xo8p7g45TnEvIacUlyS
8hxiXoMnFZelPIeY15BziitSnkPMa/Cs4qqU5xDzGnJScXXKc4h5DZ5WXJvyHGJeQ84qrkt5DjGv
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
X433WY33U433TY33R433QY33O433NY33L433KY33I433HY33F433EY33+4339Y3374336Y334433
3Y3314330Y33y433xY33v433uY33s433rd38PrWnbXY/6Xjf6Hh/6Hgf6Hi/53hf53j/5nif5ng/
5njf5Xh/5Xgf5Xi/5Hhf5Hj/43if8ng/8njf8Xh/8Xgf8Xi/8Hhf8Hj/73if73g/73jf7nh/7ngf
7vp9t09l3x7vgx/vdx/vax/vXx/vUx/vRx/vOx/vLx/vIx/vFx/vCx/v/x7v8x7v5x7rMMR6KbEu
Sqx/EuucxHomsW5JrE8S65DEeiOxrkisHxLrCtTrCMR6AY7zlliPJ9bdifV1Yh2dWC8n1sWJ9W9i
nZtYzybWrYn1aWIdmlhvJtaVifVjYl2YWP8l1nmJ9Vxi3ZZYnyXWYYn1VmJdlVg/JdZJqdc5ivWM
Yt2iH3HeFusOxfpCsY5QrBcU6wLF+j+xzk+s5xPr9sT6PLEOT6y3E+vqxPo5sU5OrGcV61bF+lSx
DlWsNxXrSsX6UbFOVKwHFes+1es8xXpOsW5TrM/0Ec5bY720WBct1j+Ldc5iPbNYtyzWJ4t1yGK9
sVhXLNYPi3XCYj2wWPcr1veKdfhivb1YVy/Wz4t18mI9vFj3Lta3i3Xs6nXrYn26WIcu1puLdeXe
yHl7rPMY6znGuo2xPmOswxjrLca6irF+YqyTGOshxrqHsb5hrGMY6xXGOqOxHnCs+xvr+8Y6vrFe
b6zLG+vvxrqc9Tqcsd5mrKsZ62fGOpmxHubOPG4R603HutKxfnSsEx3rQce6z7G+c6zjHOs1x7rM
sf5yrLMc6ynHusmxPnKsexzrG8c6xrFecaxLHOsPxzrD9TrhsR54rPsd63vHOt6xXnesy/0zHreJ
dbVj/exYJzvWw451r2N961jHOtarjnWpY/3pWGc61pOOdaNjfehYBzrWa4912WP99VhnPdZTj3XT
63XSYz30WPc81jePdcxjvfJYlzzWH/8Ej1uBXwF+BfgV4FeAXwF+BfgV4FeAXwF+BfgV4FeAXwF+
BfgV4FeAXwF+BfgV4FeAX3E917oftFm9+1jXPtav9+Nmvm4t+BW+Pi34Fb4OLfgVvt4s+BXgV4Bf
AX4F+BXgV4BfAX4F+BXgV4BfAX4F+BXgV4BfgfOWwHlL4LwlcN4SOG8JnLfEeZyv+nE78Ct8XWTw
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
3u04B3acExvOkRXnzILst8+lQ069kXPsf3PO/S/ORf/Juek/OFf9O+euf+Nc9q+c2/6Fc90/c+77
J86F/8i58R84V/49586/41z6t5xb/4Zz7V9z7v0rzkl/yTnqLzhn/TnnsD/jnPannOP+hHPeH3MO
/CPOiX/IOfIPOGf+PufQ93FOfQ/n2N/lnPs7nIt+m3PTb3Gu+k3OXb/BuezXObf9Gue6X+Xc9yuc
C3+Zc+Mvca78Rc6dv8C59Oc5t/4c59qf5dz7M5yTfppz1E9xzvpJzmE/wTntxznH/RjnvB/lHPgj
nBN/mHPkD3HO/EHOoT/AOfX7OMd+L+fc7+Fc9N2cm97Gueq7OHe9mXPZIZzbvpNz3Rs5972Bc+F3
cG48kHPlazh3HsC59JWcW1/OufalnHu/nXPSt3GO+lbOWd/COez5nNO+mXPcczjnfRPnwG/knPgN
nCO/nnPm13EOfSrn1K/lHPvVnHOfxLnoqzg3fSXnqsdx7voKzmWP5tz2SM51j+Dc9zDOhV/OufHL
OFd+KefOL+Fc+sWcW7+Ic+0Xcu793/ytgy6ttNJKK6200korrbTSSiuttP8jTZZWWmmllVZaaaWV
VlpppZVW2v+FVn4XXfrSl770pS996Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS996Utf
+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS996Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rS
l770pS996Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS996Utf+tKXvvSlL33pS1/60pe+
9KUvfelLX/rSl770pS996Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS996Utf+tKXvvSl
L33pS1/60pe+9KUvfelLX/rSl770pS996Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS99
6Utf+tKXvvSlL33pS1/60pe+9KUvfelLX/rSl770pS996Utf+tKXvvSlL33pS1/60pe+9KX/n+hf
e/5rXn9e1cN/Rxx96JE96dXhxx12RP/D+h9+xLFNr9D/+KOOO/6II3p6EYEm0RSaRjNoFs2h9UHb
Dm17tB3Q+qLtiLYT2s5ou6DtirYb2nPQdkfbA21PtOei7YX2PLS90Z6Ptg/avmj7ob0ArR/aC9H2
R3sR2gFoL0Y7EO0laAehvRTtYLSXoR2C9nK0Q9EO81+A/4xo/dH8V3UU2tFox6C9As1/L8ehHY/2
SrQT0F6FdqI/DGgno70a7TX+cKCdgnYq2mlor0M7He31aGegvQHtTLQ3op2F9ia0s9HOQTsX7c1o
/nCej3YB2lvQLkR7K9pFaG9Duxjt7WiXoF2Kdhna5WhXoF2JdhXaALSr0a5BuxZtINp1aO9Aux7t
BrRBaDeiDUZ7J9pNaEPQhqLdjHYL2rvQbkW7De12tHej3YH2HrQ70d6Ldhfa+9Dej/YBtGFoH0S7
G+1DaMPRPow2Au0jaCPRPoo2Cu1jaKPRPo42Bu0TaGPRPok2Du1TaOPRPo02Ae0zaBPRPos2Ce1z
aJPRPo82Be0LaFPRvog2De1LaNPRvow2A+0raDPRvoo2C+1raLPRvo42B+0baHPRvok2D+1baPPR
vo22AO07aAvRvou2CO0etHvR7kP7Htr30Raj/QDtfrQfoi1B+xHaUrQfoy1D+wnaA2g/RVuO9jO0
B9F+jrYC7RdoD6H9Eu1htF+hPYL2a7RH0X6D9hjab9FWov0O7XG036M9gfYHtCfR/oi2Cu1PaE+h
/RntabS/oD2D9lc0fyb5G9qzaH9HW4P2D7S1aP9EW4f2L7T1aP9G24C2Ea0DrZPQF/ifAP8C/Avw
L8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/
AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C
/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/Avw
L8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/
AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C
/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/Avw
L8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/
AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C
/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/Avw
L8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP8C/AvwL8C/AP+iky77EvxL
/EOCfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+C
fwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+
JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX
4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+C
fwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+
JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX
4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+C
fwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+
JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX
4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F+Cfwn+JfiX4F92
kuVX4F+Bf4UHCvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr
8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/A
vwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/
Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr
8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/A
vwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/
Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr
8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvwr8K/AvwL/Cvyr+0oOXHLgkgOXHLjkwCUHLjlwyYFL
Dlxy4JIDlxy45MAlB/4/lAPj70Dj71C/elNupk+i9FeBS/0aytucZwaM6tdSLufAkQKv+hTK7xzY
UmBXn0o5nwNvChzr0ygPdGBQgWn9OsoNHbhU4FufTvmiA6sKrOvXUw7pwK8C9/oMyisdmFY4B+g3
UK7pwLnC+UCfSfmnA/sK5wb9RspJHc4HCucJfRblqQ7nCIVzhubc1eG8oXD+0GdTPuvwb4WYPody
XIdtFZ6jz6W81+G1FF5Tv5lyYYf3UnhPfR7lxw77orBP+nzKmR32VWGf9QWURzt8FoXPpN9CubXD
Z1X4zPpCyrcdvguF70S/lXJwh+9K4TvTF1Fe7vBdKnyn+m2Uqzt81wrfub6Y8neHY6FwTPTbKad3
OFYKx0xfQnm++z0NceiTadxBX8rjAOBQ45zgcB5WOP87nJMVrgEO52eF64DDuVrhWuBw3la4Hjic
wxWuCQ7nc4XrgsO5XeHa4HCeV7g+OJzzFa4RDud/heuEw7VA4VrhcF1QuF44XCMUrhkO1wuF64ZD
U/i3Q0xBc9hGYVuH5yg81+E1FF7L4TUVXtvhPRTey+E9Fd7bYR8U9sVhnxT2zWEfFfbVYZ8V9t3h
Myh8FofPpPDZHD6jwmfVl/FYCM5BGudFt5i4c98n9tz3iD93HzHo7iUO3T3EoltEPLrvEpNuIXHp
vkNsugXEp/s2MermE6fuW8Sqm0e8OmbWzSVu3TeIXTeH+HVfJ4bdbOLYfY1YdrOIZ/dVYtrNJK7d
V4htN4P4dv4cgs/i/PkEn835cws+q76cx4Nw/tW4NrhpdL5zX6RznptK5z33BTr3uSl0/nOfp3Og
m0znQfc5Ohe6SXQ+dJ+lc6KbSOdF9xk6N7oJdH50n6ZzpBtP50nH50o3js6X7pN0znRj6bzpPkHn
TjeGzp/u43QOdaPpPOo+RudSN4rOp+6jdE51I+m86j5C51Y3gs6v7sN0jtVX8JgYrj0a10c3nK4z
7kN0rXF30/XGfZCuOW4YXXfcB+ja495P1x/3ProGubvoOuTeS9cidyddj9x76Jrk7qDrkns3XZvc
7XR9cnyNcrfSdcq9i65V7ha6Xrmb6ZrlhtJ1yw2ha5e7ia5f7p10DXOD6TrmbqRrmRtE1zN3A13T
3PV0XXPvoGubvpLHBXHd1fAI7jq6vruBdI1319J13l1D13p3NV3v3QC65rur6LrvrqRrv7uCrv/u
cvIA7jLyAe5S8gLuEvID7u3kCdzF5AscewN3EfkD91byCO5C8gnuLeQV3AXkF9z55BnceeQb3JvJ
O7hzyT+4c8hDuLPJR7g3kZdwZ5GfcG8kT6Gv4rFRPEfDJ7kzyVe5N5C3cmeQv3KvJ4/lTief5V5H
XsudRn7LnUqey51Cvsu9lryXew35L/dq8mDuZPJh7iTyYu5E8mOOPZk7gXyZeyV5M3c8+TN3HHk0
dyz5NPcK8mruGPJr7mjybO4o8m3uSPJurj/5N3cEeTh3OPk4dxh5OT2Ax4fxXWm/v4eSn3UvJ0/r
DiFf615G3tYdTP7WvZQ8rjuIfK57CXlddyD5Xfdi8rzuAPK97kXkfd3+5H/dC8kDu37kgx17Ybcf
+WG3L3litw/5Yvd88sZub/LH7nnkkd1e5JPdc8kruz3JL7s9yDO73ck3u+eQd3a7kX92u5KH1lfz
GDn+RrQ/brtQHuF2plzC7UT5hNuRcgrXl/IKtwPlFm57yi/cdpRjuD6UZzhHuYazlG84QzmH05R3
OEW5h5OUfzjOQfyUg89DbCflIraD8hG7kXISu4HyEvtvyk3sespP7L8oR7HrKE+x/6Rcxa6lfMX+
g3IWu4byFvt3yl30NTxPADY0/pbss5S/2b9RDmdXUx5n/0q5nH2G8jn7F8rp7NOU19k/U25nn6L8
zv6Jcjy7ivI8+0fK9eyTlO/ZP1DOZ5+gvM9y7mcfp/zP/o5yQLuS8kD7W8oF7WOUD9rfUE5oH6W8
0P6ackP7COWH9leUI9qHKU+0v6Rc0T5E+aL9BeWM+lqeK8E5QYMhu4LyZvtzyp3tg5Q/259RDm2X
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
tSbmNFpvYk6lNSfmFFp3Yl5La0/Ma2j9iXk1rUExJ9M6FMNrUcyJtB7FvIrWpJgTaF2KeSWtTTHH
0/oUcxytUTHH0joV8wpaq2KOofUq5mhas2KOonUr5khau2L60/oVcwStYdG38Bo7/H1peAhzOK3j
MYfRWh5zKK3nMS+nNT3mEFrXY15Ga3vMwbS+x7yU1viYg2idj3kJrfUxB9J6H/NiWvNjDqB1P+ZF
tPbH7E/rfwyvATL9aB2QeQGtBTL70Xogsy+tCTL70Log83xaG2T2pvVB5nm0RsjsReuEzHNprZDZ
k9YLmT1ozZDZndYNmefQ2iH9Ll5nCM60f/3daP2U2ZXWUJldaB2V2ZnWUpmdaD2V2ZHWVJm+tK7K
7EBrq8z2tL7KbEdrrEwfWmdlHK21MpbWWxlDa66MpnVXhtdeGUnrr4ygNVh+KaZfh6U7aS2W7qD1
WHojrcnSG2hdlv43rc3S62l9lv4XrdHS62idlv4nrdXSa2m9lv4HrdnSt/JaS5xvNL5nvYbWrem/
09o1/SytX9N/ozVsejWtY9N/pbVs+hlaz6b/Qmva9NO0rk3/mda26adofZv+E61x06tonZv+I611
00/SejfNa970E7TuTf+e1r7px2n9m/4drYHTK2kdnP4trYXTj9F6OP0bWhOnH6V1cfrXtDZOP0Lr
4/SvaI2cfpjWyelf0lo5fRuvN/W5EP7e9EO0XlD/gtYM6hW0blD/nNYO6gdp/aD+Ga0h1MtpHaH+
Ka0l1A/QekL9E1pTqJfRukL9Y1pbqJfS+kL9I1pjqJfQOkPNaw31/bTeUP+A1hzqxbTuUH+f1h7q
79H6Q30frUHU99I6RH0PrUXUi2g9ov4urUnUC2ldov4OrU3UC2h9ov42rVHUt/OaW1x/NLjT82md
pv4WrdXU82i9pv4mrdnUc2ndpv4Grd3Uc2j9pv46reHUs2kdp/4areXUs2g9p/4qrenUM2ldp/4K
re3UM2h9p+Y1nno6rfPUX6K1nnoarffUX6Q1n3oqrfvUX6C1n3oKrf/Un6c1oHoyrQPVn6O1oHoS
rQfVn6U1oXoirQvVn6G1ofrdvO4Y116N84+eQOtj9adpjaweT+tk9adoraweR+tl9SdpzaweS+tm
9Sdo7aweQ+tn9cdpDa0eTeto9cdoLa0eRetp9UdpTa0eSetqNa+t1SNofa3+MK2x1cNpna3+EK21
1XfTelv9QVpzq4fRulv9AVp7q99P62/1+2gNrr6L1uHq99JaXH0nrcfV76E1ufoOXnuN8432+UA/
WgeuX0BrwfV+tB5c70trwvU+tC5cP5/Whuu9aX24fh6tEdd70Tpx/VxaK673pPXieg9aM653p3Xj
+jm0dlzvRuvHNa8h17vQOnK9M60l1zvRenK9I60p131pXbnegdaW6+1pfbnejtaY6z60zlw7Wmuu
La0314bWnGtN6861orXnOqx9/3/beHXxiMACAA==
EOMESH
gunzip -c "$RUN/mesh2a.gz" > "$RUN/mesh2a.gen" || fail "mesh decode"

python3 - "$RUN" <<'EOPY' || fail "deck generation"
import sys, os
run = sys.argv[1]
head = r"""SOLID + TWO FLUIDS 2D ADVECTION

&OUTPUTS
  output_t  = 0.0, 1.0
  output_dt = 1.0
/

&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt_factor = 1.0
/

&MESH
  mesh_file = 'mesh2a.gen'
/

&PHYSICS
  fluid_flow = .false.
  vof_advection  = .true.
/

&ADVECTION_VELOCITY
  velocity_constant = 6.0, 0.0, 0.0
/

&FLOW_DRIVER new_driver = .true. /

&FLOW_OPTIONS
  active = .true.
  courant_number = 0.5
/

&FLOW_PREDICTOR
  rel_tol = 1.0e-12
  abs_tol = 0.0
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/

&FLOW_CORRECTOR
  rel_tol = 1.0e-12
  abs_tol = 0.0
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/

&VOLUMETRACKING
  active = t
  subcycles = 2
/

&NUMERICS
  dt_constant = 0.0625
/

&FLOW_BC
  face_sets = 1, 2, 3, 4, 5
  condition = 'slip'
/

&INTERFACES
  vof_method = 'divide'
  vof_tolerance = 1.0e-2
/

"""
mats = {
 'wall': """&MATERIAL
  material_name = 'wall'
  material_number = {n}
  density = 1.0
/

&PHASE
  name = 'wall'
  property_name(1) = 'density', property_constant(1) = 1.0
/

&MATERIAL_SYSTEM
  name = 'wall'
  phases = 'wall'
/
""",
 'water': """&MATERIAL
  material_name = 'water'
  material_number = {n}
  density = 1.0
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_constant(4) = 0.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
""",
 'oil': """&MATERIAL
  material_name = 'oil'
  material_number = {n}
  density = 1.0
/

&PHASE
  name = 'oil'
  property_name(1) = 'density', property_constant(1) = 2.0
  property_name(3) = 'viscosity',     property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_constant(4) = 0.0
/

&MATERIAL_SYSTEM
  name = 'oil'
  phases = 'oil'
/
""",
 'void': """&MATERIAL
  material_name = 'void'
  material_number = {n}
  density = 0.0
/
"""}
cases = {
  'A': {'wall': 1, 'water': 2, 'oil': 3},
  'B': {'water': 1, 'wall': 2, 'oil': 3},
  'C': {'water': 1, 'oil': 2, 'wall': 3},
  'V': {'water': 1, 'wall': 2, 'void': 3},
}
for tag, num in cases.items():
    second = 'oil' if 'oil' in num else 'void'
    bodies = f"""&BODY
  surface_name = 'box'
  length = 40.0, 40.0, 0.6
  translation_pt = 0.0, 0.0, -0.5
  material_number = {num['wall']}
  temperature = 0.0
/

&BODY
  surface_name = 'plane'
  axis = 'x'
  rotation_angle = 0, 0, 26.5650511770780
  translation_pt = -6.0, 0.0, 0.0
  material_number = {num[second]}
  temperature = 0.0
/

&BODY
  surface_name = 'background'
  material_number = {num['water']}
  temperature = 0.0
/

"""
    order = sorted(num, key=lambda m: num[m])
    text = head + bodies + "\n".join(mats[m].replace('{n}', str(num[m])) for m in order)
    open(os.path.join(run, f'case{tag}.inp'), 'w').write(text)
EOPY

runcase() { # tag nprocs
  local tag=$1 np=$2 d="$RUN/np$2"
  mkdir -p "$d"; cp "$RUN/mesh2a.gen" "$RUN/case$tag.inp" "$d/"
  ( cd "$d" && timeout 600 mpirun -np "$np" "$EXE" "case$tag.inp" > "case$tag.stdout" 2>&1 )
  local rc=$?
  rm -f "$d"/core*
  if [ $rc -ne 0 ]; then
    grep -E "FATAL|PANIC|Segmentation|terminated" "$d/case$tag.stdout" | head -5
    fail "truchas run case $tag on $np rank(s) failed (rc=$rc)"
  fi
  echo "verify: case $tag np=$np completed"
}

for t in A B C V; do runcase $t 1; done
runcase B 2
runcase C 2

python3 - "$RUN" <<'EOPY' || fail "volume fraction checks failed"
import sys, os, subprocess, tempfile
import numpy as np
run = sys.argv[1]
H5DUMP = '/opt/truchas-tpl/bin/h5dump'

def ds(h5, path, ncol):
    with tempfile.TemporaryDirectory() as d:
        out = os.path.join(d, 'x.bin')
        r = subprocess.run([H5DUMP, '-d', path, '-b', 'LE', '-o', out, h5],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if r.returncode != 0:
            raise SystemExit(f'cannot read {path} from {h5}')
        a = np.fromfile(out, dtype='<f8')
    return a.reshape(-1, ncol)

def attr_time(h5, series):
    r = subprocess.run([H5DUMP, '-a', f'/Simulations/MAIN/Series Data/Series {series}/time', h5],
                       capture_output=True, text=True)
    for line in r.stdout.splitlines():
        line = line.strip()
        if line.startswith('(0):'):
            return float(line.split(':', 1)[1])
    raise SystemExit('no time attribute')

def fieldnames(h5, series):
    names = []
    for k in (1, 2, 3):
        r = subprocess.run([H5DUMP, '-a', f'/Simulations/MAIN/Series Data/Series {series}/VOF/FIELDNAME{k}', h5],
                           capture_output=True, text=True)
        val = None
        for line in r.stdout.splitlines():
            line = line.strip()
            if line.startswith('(0):'):
                val = line.split(':', 1)[1].strip().strip('"').strip()
        names.append(val)
    return names

cases = {
  'A': {'wall': 1, 'water': 2, 'oil': 3},
  'B': {'water': 1, 'wall': 2, 'oil': 3},
  'C': {'water': 1, 'oil': 2, 'wall': 3},
  'V': {'water': 1, 'wall': 2, 'void': 3},
}
ok = True
def check(cond, msg):
    global ok
    print(('  ok   ' if cond else '  FAIL ') + msg)
    if not cond: ok = False

results = {}
for np_, tags in ((1, 'ABCV'), (2, 'BC')):
    for tag in tags:
        num = cases[tag]
        h5 = os.path.join(run, f'np{np_}', f'case{tag}_output', f'case{tag}.h5')
        if not os.path.exists(h5):
            check(False, f'{tag}/np{np_}: output file missing'); continue
        t2 = attr_time(h5, 2)
        check(abs(t2 - 1.0) < 1e-9, f'{tag}/np{np_}: final output at t=1 (got {t2})')
        names = fieldnames(h5, 1)
        cols = {}
        for m, n in num.items():
            want = 'VOF%04d' % n
            check(want in names, f'{tag}/np{np_}: VOF column for material {n} present')
            if want in names: cols[m] = names.index(want)
        v1 = ds(h5, '/Simulations/MAIN/Series Data/Series 1/VOF', 3)
        v2 = ds(h5, '/Simulations/MAIN/Series Data/Series 2/VOF', 3)
        w = cols['wall']
        check(np.all(np.isfinite(v2)), f'{tag}/np{np_}: all final volume fractions finite')
        check(np.all(v2 >= -1e-10) and np.all(v2 <= 1 + 1e-10), f'{tag}/np{np_}: final volume fractions within [0,1]')
        dw = np.abs(v2[:, w] - v1[:, w]).max()
        check(dw < 1e-10, f'{tag}/np{np_}: solid volume fraction unchanged (max change {dw:.3e})')
        check(abs(v1[:, w].sum() - 240.25) < 1e-6, f'{tag}/np{np_}: initial solid volume as constructed')
        rs = np.abs(v2.sum(axis=1) - 1.0).max()
        check(rs < 1e-8, f'{tag}/np{np_}: per-cell volume fractions sum to 1 (max dev {rs:.3e})')
        fl = [cols[m] for m in num if m != 'wall']
        f1 = v1[:, fl].sum(); f2 = v2[:, fl].sum()
        check(abs(f2 - f1) < 1e-6 * f1, f'{tag}/np{np_}: total fluid+void volume conserved ({f1:.6f} -> {f2:.6f})')
        sec = 'oil' if 'oil' in num else 'void'
        moved = v1[:, cols[sec]].sum() - v2[:, cols[sec]].sum()
        check(100.0 < moved < 300.0, f'{tag}/np{np_}: {sec} region advected (volume change {moved:.3f})')
        results[(tag, np_)] = {m: v2[:, c] for m, c in cols.items()}

# Results must not depend on how materials are numbered.
for np_, ref, others in ((1, 'A', 'BC'), (2, 'B', 'C')):
    if (ref, np_) not in results: continue
    for o in others:
        if (o, np_) not in results: continue
        for m in ('wall', 'water', 'oil'):
            d = np.abs(results[(ref, np_)][m] - results[(o, np_)][m]).max()
            check(d < 1e-8, f'np{np_}: {m} field identical for numbering {ref} vs {o} (max diff {d:.3e})')

sys.exit(0 if ok else 1)
EOPY

echo PASS
exit 0
