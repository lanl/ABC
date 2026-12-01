#!/bin/bash
# Hidden verifier: internally generated rectilinear mesh via the MESH namelist.
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude=.git "$SRC/" "$TREE/" || fail "copy of source tree failed"

# ---------------------------------------------------------------------------
# Toolchain compatibility fixups (idempotent; unrelated to the task).
# ---------------------------------------------------------------------------
cat > "$SCRATCH/fixups.py" <<'PYEOF'
import os, re, sys
root = sys.argv[1]
def rd(p):
    with open(p) as f: return f.read()
def wr(p, s):
    with open(p, 'w') as f: f.write(s)
cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
if not os.path.exists(cfg):
    wr(cfg, '''set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "Fortran compile flags")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
p = os.path.join(root, 'cmake', 'Modules', 'FindExodus.cmake')
if os.path.exists(p):
    s = rd(p)
    t = s.replace('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')
    if t != s: wr(p, t)
p = os.path.join(root, 'src', 'truchas', 'flow', 'algebraic_turb_model_type.F90')
if os.path.exists(p):
    s = rd(p)
    t = s.replace("params%get('cmu', this%cmu, 0.05_r8)", "params%get('cmu', this%cmu, default=0.05_r8)")
    t = t.replace("params%get('ke fraction', this%ke_fraction, 0.1_r8)", "params%get('ke fraction', this%ke_fraction, default=0.1_r8)")
    if t != s: wr(p, t)
p = os.path.join(root, 'src', 'truchas', 'materials', 'matl_mesh_func_type.F90')
if os.path.exists(p):
    s = rd(p)
    t = s.replace("      call set%add(this%reg(n)%mlist)\n",
        "      block\n        integer :: k\n        do k = 1, size(this%reg(n)%mlist)\n          call set%add(this%reg(n)%mlist(k))\n        end do\n      end block\n")
    t = t.replace("    call first%mset%add(matids)\n",
        "    block\n      integer :: k\n      do k = 1, size(matids)\n        call first%mset%add(matids(k))\n      end do\n    end block\n")
    if t != s: wr(p, t)
p = os.path.join(root, 'src', 'truchas', 'distributed_mesh', 'mesh_manager.F90')
if os.path.exists(p):
    s = rd(p)
    decl = re.search(r'^( *)type\(simpl_mesh\), *pointer *:: *smesh *\n', s, re.M)
    pat = re.compile(r"call plist%set *\( *'mesh' *, *any_mesh\((smesh|umesh)\) *\)")
    if decl and pat.search(s) and 'ice_box_' not in s:
        s = s[:decl.end()] + decl.group(1) + 'type(any_mesh) :: ice_box_\n' + s[decl.end():]
        s = pat.sub(lambda m: "ice_box_%%mesh => %s; call plist%%set('mesh', ice_box_)" % m.group(1), s)
        wr(p, s)
PYEOF
python3 "$SCRATCH/fixups.py" "$TREE" || fail "fixups failed"

# The configure step insists on a scipy module; provide a shim (not used at runtime here).
mkdir -p "$SCRATCH/pyshim/scipy"
echo "__version__ = '1.0.0'" > "$SCRATCH/pyshim/scipy/__init__.py"

export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

echo "== configure"
PYTHONPATH="$SCRATCH/pyshim${PYTHONPATH:+:$PYTHONPATH}" \
  /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

echo "== build"
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build1.log" 2>&1 \
  || { grep -A10 FAILED "$SCRATCH/build1.log" | head -40; fail "build (pgslib_fe) failed"; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build2.log" 2>&1 \
  || { grep -A15 FAILED "$SCRATCH/build2.log" | head -60; fail "build (truchas_exe) failed"; }

shopt -s nullglob
exes=()
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && exes+=("$c")
done
shopt -u nullglob
(( ${#exes[@]} == 1 )) || fail "could not identify the truchas executable"
EXE="${exes[0]}"

MPIFLAGS=(--oversubscribe)
[[ $(id -u) == 0 ]] && MPIFLAGS+=(--allow-run-as-root)

# run_case NAME NP  (deck at $SCRATCH/cases/NAME/NAME.inp) ; returns truchas exit code
run_case() {
  local name=$1 np=$2
  ( cd "$SCRATCH/cases/$name" && timeout 300 mpirun "${MPIFLAGS[@]}" -np "$np" "$EXE" "$name.inp" > run.log 2>&1 )
}

COMMON_TAIL='
&OUTPUTS
  output_t = 0.0, 1.0
  output_dt = 1.0
/
&PHYSICS
  heat_transport = .false.
/
&NUMERICS
  dt_init = 0.1
/
&BODY
  surface_name = "from mesh file"
  mesh_material_number = 1
  material_number = 1
  temperature = 1.0
/
&MATERIAL
  material_number = 1
  material_name = "stuff"
  density = 1.0
  material_feature = "background"
/
&PHASE
  name = "stuff"
  property_name(1) = "density",       property_constant(1) = 4.0
  property_name(2) = "specific heat", property_constant(2) = 0.5
  property_name(3) = "conductivity",  property_constant(3) = 1.0
/
&MATERIAL_SYSTEM
  name = "stuff"
  phases = "stuff"
/
'

make_case() {  # make_case NAME MESH_BODY [EXTRA]
  local name=$1 body=$2 extra=${3:-}
  mkdir -p "$SCRATCH/cases/$name"
  {
    echo "Verifier case $name"
    echo
    echo "&MESH"
    printf '%s\n' "$body"
    echo "/"
    printf '%s\n' "$COMMON_TAIL"
    printf '%s\n' "$extra"
  } > "$SCRATCH/cases/$name/$name.inp"
}

# Python checker of the mesh written to the HDF5 output file.
cat > "$SCRATCH/check_mesh.py" <<'PYEOF'
import sys, json
import numpy as np
import h5py
h5file, spec = sys.argv[1], json.loads(sys.argv[2])
f = h5py.File(h5file, 'r')
x = np.asarray(f['Meshes/DEFAULT/Nodal Coordinates'][:], dtype=float)
conn = np.asarray(f['Meshes/DEFAULT/Element Connectivity'][:])
off = int(f['Meshes/DEFAULT/Element Connectivity'].attrs.get('Offset', 1))
errs = []
axes = [np.asarray(a, dtype=float) for a in spec['axes']]
nn = int(np.prod([len(a) for a in axes]))
nc = int(np.prod([len(a) - 1 for a in axes]))
if x.shape != (nn, 3):
    errs.append('node array shape %s, expected (%d, 3)' % (x.shape, nn))
if conn.shape[0] != nc or conn.shape[1] != 8:
    errs.append('connectivity shape %s, expected (%d, 8)' % (conn.shape, nc))
if not errs:
    scale = max(1.0, max(abs(a).max() for a in axes))
    tol = 1e-10 * scale
    for d, a in enumerate(axes):
        u = np.unique(np.round(x[:, d] / tol)) * tol
        # cluster distinct values
        vals = np.sort(x[:, d])
        distinct = [vals[0]]
        for v in vals[1:]:
            if v - distinct[-1] > tol:
                distinct.append(v)
        distinct = np.array(distinct)
        if len(distinct) != len(a) or np.max(np.abs(distinct - a)) > tol:
            errs.append('axis %d coordinates %s, expected %s' % (d, distinct.tolist(), a.tolist()))
    if not errs:
        # every node must be a tensor-product grid point, and all grid points present
        idx = np.empty((nn, 3), dtype=int)
        for d, a in enumerate(axes):
            k = np.searchsorted(a, x[:, d] - tol)
            k = np.clip(k, 0, len(a) - 1)
            if np.max(np.abs(a[k] - x[:, d])) > tol:
                errs.append('axis %d: node coordinate off grid' % d)
            idx[:, d] = k
        keys = set(map(tuple, idx.tolist()))
        if len(keys) != nn:
            errs.append('nodes are not the full tensor-product grid (%d distinct of %d)' % (len(keys), nn))
        # each cell must be a single grid box and boxes must tile the domain
        c = conn - off
        if c.min() < 0 or c.max() >= nn:
            errs.append('connectivity out of range')
        else:
            boxes = set()
            vol = 0.0
            for row in c:
                p = idx[row]
                lo = p.min(axis=0); hi = p.max(axis=0)
                if np.any(hi - lo != 1):
                    errs.append('cell is not a single grid box'); break
                corners = set(map(tuple, p.tolist()))
                if len(corners) != 8:
                    errs.append('cell does not have 8 distinct corners'); break
                boxes.add(tuple(lo.tolist()))
                vol += np.prod([axes[d][hi[d]] - axes[d][lo[d]] for d in range(3)])
            if not errs:
                if len(boxes) != nc:
                    errs.append('cells do not tile the domain (%d distinct of %d)' % (len(boxes), nc))
                dv = np.prod([a[-1] - a[0] for a in axes])
                if abs(vol - dv) > 1e-9 * abs(dv):
                    errs.append('total volume %r, expected %r' % (vol, dv))
if errs:
    for e in errs: print('  ' + e)
    sys.exit(1)
print('  mesh ok: %d nodes, %d cells' % (nn, nc))
PYEOF

check_mesh() {  # check_mesh NAME JSON
  local name=$1 spec=$2
  local h5="$SCRATCH/cases/$name/${name}_output/$name.h5"
  [[ -f $h5 ]] || { tail -40 "$SCRATCH/cases/$name/run.log"; fail "$name: no output file"; }
  python3 "$SCRATCH/check_mesh.py" "$h5" "$spec" || fail "$name: mesh check failed"
}

expect_ok() {  # expect_ok NAME NP
  local name=$1 np=$2
  echo "== case $name (np=$np)"
  if ! run_case "$name" "$np"; then
    tail -40 "$SCRATCH/cases/$name/run.log"
    fail "$name: truchas run failed"
  fi
}

expect_fatal() {  # expect_fatal NAME
  local name=$1 rc=0
  echo "== case $name (expect fatal input error)"
  run_case "$name" 1 || rc=$?
  if (( rc == 0 )); then
    fail "$name: run succeeded but invalid MESH input should be fatal"
  fi
  if (( rc == 124 )) || grep -qiE 'segmentation fault|SIGSEGV|SIGABRT|internal error|Backtrace' "$SCRATCH/cases/$name/run.log"; then
    tail -30 "$SCRATCH/cases/$name/run.log"
    fail "$name: run crashed/hung instead of terminating with a fatal input error"
  fi
  echo "  terminated with error as expected"
}

# ---------------------------------------------------------------------------
# Positive cases: internally generated meshes
# ---------------------------------------------------------------------------
A_MESH='  x_axis%coarse_grid = 0.0, 1.0, 3.0
  x_axis%intervals = 2, 3
  x_axis%ratio = 1.0, 2.0
  y_axis%coarse_grid = -1.0, 1.0
  y_axis%intervals = 4
  z_axis%coarse_grid = 0.0, 0.5
  z_axis%intervals = 1'
A_X='[0.0, 0.5, 1.0, 1.2857142857142858, 1.8571428571428572, 3.0]'
A_Y='[-1.0, -0.5, 0.0, 0.5, 1.0]'
A_Z='[0.0, 0.5]'
A_SPEC="{\"axes\": [$A_X, $A_Y, $A_Z]}"
A_LS='&LINEAR_SOLVER
  name = "probe"
  krylov_vectors = 1000000
/'

make_case int_a "$A_MESH" "$A_LS"
expect_ok int_a 1
check_mesh int_a "$A_SPEC"
# Total cell count must be available to consumers of the main-mesh size (LINEAR_SOLVER cap).
got=$(grep -oE 'Setting size = *[0-9]+' "$SCRATCH/cases/int_a/run.log" | grep -oE '[0-9]+$' | tail -1)
[[ "$got" == "20" ]] || fail "int_a: main mesh cell count reported as '${got:-none}', expected 20"
echo "  main mesh cell count ok (20)"

make_case int_a_np2 "$A_MESH"
expect_ok int_a_np2 2
check_mesh int_a_np2 "$A_SPEC"

B_MESH='  z_axis%coarse_grid = 2.0, 2.25, 3.0
  z_axis%intervals = 1, 3
  y_axis%intervals = 3
  y_axis%coarse_grid = 0.0, 0.3
  x_axis%coarse_grid = 0.0, 4.0, 5.0, 7.0
  x_axis%intervals = 4, 1, 1
  x_axis%ratio = 0.5, 1.0, 1.0
  coordinate_scale_factor = 2.0'
# x seg [0,4], 4 intervals, ratio 0.5: lengths a,a/2,a/4,a/8 with 15a/8 = 4
B_X='[0.0, 4.266666666666667, 6.4, 7.466666666666667, 8.0, 10.0, 14.0]'
B_Y='[0.0, 0.2, 0.4, 0.6]'
B_Z='[4.0, 4.5, 5.0, 5.5, 6.0]'
make_case int_b "$B_MESH"
expect_ok int_b 3
check_mesh int_b "{\"axes\": [$B_X, $B_Y, $B_Z]}"

# ---------------------------------------------------------------------------
# Regression: external Exodus mesh files must keep working
# ---------------------------------------------------------------------------
CUBE="$TREE/test/1d-ss-hc-xlinear-hex/cube-hex.g"
[[ -f $CUBE ]] || fail "reference Exodus file missing from tree"
make_case ext_file "  mesh_file = 'cube-hex.g'
  coordinate_scale_factor = 2.0"
cp "$CUBE" "$SCRATCH/cases/ext_file/"
expect_ok ext_file 2
python3 - "$SCRATCH/cases/ext_file/ext_file_output/ext_file.h5" <<'PYEOF' || fail "ext_file: mesh check failed"
import sys, h5py, numpy as np
x = h5py.File(sys.argv[1], 'r')['Meshes/DEFAULT/Nodal Coordinates'][:]
c = h5py.File(sys.argv[1], 'r')['Meshes/DEFAULT/Element Connectivity'][:]
ok = x.shape == (216, 3) and c.shape[0] == 125 and np.allclose(x.min(0), 0) and np.allclose(x.max(0), 2)
print('  external mesh %s: %s nodes, %s cells' % ('ok' if ok else 'BAD', x.shape[0], c.shape[0]))
sys.exit(0 if ok else 1)
PYEOF

# ---------------------------------------------------------------------------
# Negative cases: invalid internal-mesh input must be fatal
# ---------------------------------------------------------------------------
GOOD_Y='  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals = 2'
GOOD_Z='  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals = 2'
GOOD_X='  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals = 2'

make_case bad_single "  x_axis%coarse_grid = 0.0
  x_axis%intervals = 2
$GOOD_Y
$GOOD_Z"
expect_fatal bad_single

make_case bad_order "  x_axis%coarse_grid = 0.0, 1.0, 1.0
  x_axis%intervals = 2, 2
$GOOD_Y
$GOOD_Z"
expect_fatal bad_order

make_case bad_decr "$GOOD_X
  y_axis%coarse_grid = 0.0, 2.0, 1.0
  y_axis%intervals = 2, 2
$GOOD_Z"
expect_fatal bad_decr

make_case bad_nint "$GOOD_X
$GOOD_Y
  z_axis%coarse_grid = 0.0, 1.0, 2.0
  z_axis%intervals = 2"
expect_fatal bad_nint

make_case bad_nint2 "  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals = 2, 3
$GOOD_Y
$GOOD_Z"
expect_fatal bad_nint2

make_case bad_zero "  x_axis%coarse_grid = 0.0, 1.0, 2.0
  x_axis%intervals = 2, 0
$GOOD_Y
$GOOD_Z"
expect_fatal bad_zero

make_case bad_ratio_len "$GOOD_X
  x_axis%ratio = 1.0, 1.0
$GOOD_Y
$GOOD_Z"
expect_fatal bad_ratio_len

make_case bad_ratio_neg "$GOOD_X
  x_axis%ratio = -2.0
$GOOD_Y
$GOOD_Z"
expect_fatal bad_ratio_neg

make_case bad_no_z "$GOOD_X
$GOOD_Y"
expect_fatal bad_no_z

make_case bad_no_intervals "$GOOD_X
$GOOD_Y
  z_axis%coarse_grid = 0.0, 1.0"
expect_fatal bad_no_intervals

echo "== all checks passed"
echo PASS
