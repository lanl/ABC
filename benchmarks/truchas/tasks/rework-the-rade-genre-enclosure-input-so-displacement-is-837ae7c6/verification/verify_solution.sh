#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

TPL=/opt/truchas-tpl
FC=gfortran-11; CC=gcc-11
command -v $FC >/dev/null || FC=gfortran
command -v $CC >/dev/null || CC=gcc
T=$SRC/src/truchas; R=$SRC/src/tools/RadE
MESH=$SRC/test/vfrad3/vfrad3.gen
[[ -f $MESH ]] || fail "missing $MESH"

# ---------------------------------------------------------------- build
B=$SCRATCH/build; mkdir -p $B
cat > $B/driver.F90 <<'EOF'
program encl_driver
  use re_utilities
  use re_encl_type
  use re_exodus_encl
  use parameter_list_type
  use scl
  implicit none
  integer :: lun, ios, stat
  type(encl) :: e
  type(parameter_list) :: params
  character(:), allocatable :: errmsg
  character(1024) :: infile, outfile
  call scl_init
  call get_command_argument(1, infile)
  call get_command_argument(2, outfile)
  open(newunit=lun, file=trim(infile), status='old', action='read', iostat=ios)
  if (ios /= 0) call re_halt('unable to open input file')
  call read_enclosure_namelist(lun, params)
  call init_encl(e, params, stat, errmsg)
  if (stat /= 0) call re_halt('error creating the enclosure: ' // errmsg)
  call e%write(trim(outfile))
  call scl_finalize
end program
EOF
FILES="$T/utilities/kinds.F90 $T/utilities/string_utilities.F90 $T/utilities/input_utilities.F90
$T/exodus/exodus_c_binding.F90 $T/exodus/exodus_file_type.F90 $T/exodus/exodus_mesh_type.F90 $T/exodus/exodus_mesh_io.F90
$T/distributed_mesh/facet_hash_type.F90
$T/physics/enclosure_radiation/netcdf_c_binding.F90 $T/physics/enclosure_radiation/netcdf_file_type.F90
$T/physics/enclosure_radiation/rad_encl_file_type.F90
$R/scl.F90 $R/f90_assert.F90 $R/re_utilities.F90 $R/re_encl_type.F90 $R/re_exodus_encl.F90"
(
  set -e
  cd $B
  objs=""
  for f in $FILES; do
    b=$(basename $f .F90)
    cpp -traditional-cpp -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -I$R -P $f > $b.f90
    $FC -c -O1 -ffree-line-length-none -fallow-invalid-boz -I$TPL/lib -I. $b.f90 -o $b.o
    objs="$objs $b.o"
  done
  $CC -c $R/scl_f77.c -o scl_f77.o
  $FC -c -ffree-line-length-none -I$TPL/lib -I. driver.F90 -o driver.o
  $FC -o encl_driver driver.o $objs scl_f77.o -L$TPL/lib -Wl,-rpath,$TPL/lib -lpetaca -lyajl -lexodus -lnetcdf
) > $SCRATCH/build.log 2>&1 || { grep -i -B2 -A6 "error" $SCRATCH/build.log | head -60; fail "compilation of the enclosure modules failed"; }
DRV=$B/encl_driver

# ---------------------------------------------------------------- meshes
W=$SCRATCH/run; mkdir -p $W; cd $W
cp $MESH vfrad3.gen
$TPL/bin/ncdump vfrad3.gen > v.cdl || fail "ncdump failed"
grep -q '^ eb_prop1 = 1, 2, 3 ;' v.cdl || fail "unexpected vfrad3 mesh block ids"
mkmesh() { sed "s/^ eb_prop1 = 1, 2, 3 ;/ eb_prop1 = $2 ;/" v.cdl > $1.cdl && $TPL/bin/ncgen -k classic -o $1.gen $1.cdl || fail "ncgen $1"; }
mkmesh renum "7, 4, 9"          # shell=7 core=4 casting=9
mkmesh cubit "10001, 2, 10003"  # Cubit-style secondary IDs
mkmesh mod100 "101, 202, 10303"

deck() { # name mesh ssids extra-lines...
  local n=$1 m=$2 ss=$3; shift 3
  { echo "&ENCLOSURE"; echo "  name = 'encl'"; echo "  mesh_file = '$m'"; echo "  side_set_ids = $ss"
    for l in "$@"; do echo "  $l"; done; echo "/"; } > $n.inp
}
run_ok() { "$DRV" $1.inp $1.nc > $1.log 2>&1 </dev/null; local rc=$?
  [[ $rc -eq 0 && -f $1.nc ]] || { tail -5 $1.log; fail "case $1 should succeed (rc=$rc)"; }; }
run_bad() { "$DRV" $1.inp $1.nc > $1.log 2>&1 </dev/null; local rc=$?
  [[ $rc -ne 0 ]] || fail "case $1 should terminate with an error but exited 0"; }

SYM="symmetries = 'mirrorx', 'mirrory', 'mirrorz'"
# Positive cases
deck base  vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.0, 0.0, 0.0"
deck d2    vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck d1    vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 1" "displacement = -0.05, 0.25, 0.125"
deck d12   vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2, 1" "displacement = 0.5, 0.5, -0.5"
deck s2    vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "coord_scale_factor = 2.0" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck s0    vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "coord_scale_factor = 2.0" "displace_block_ids = 2" "displacement = 0.0, 0.0, 0.0"
deck rn    renum.gen  "3, 4" "ignore_block_ids = 9" "$SYM" "displace_block_ids = 4" "displacement = 0.1, -0.2, 0.3"
deck cb    cubit.gen  "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck cbd1  cubit.gen  "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 1" "displacement = -0.05, 0.25, 0.125"
deck cbx   cubit.gen  "3, 4" "exodus_block_modulus = 10000" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck cb0   cubit.gen  "3, 4" "exodus_block_modulus = 0" "ignore_block_ids = 10003" "$SYM" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck m100  mod100.gen "3, 4" "exodus_block_modulus = 100" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, -0.2, 0.3"
deck m100d mod100.gen "3, 4" "exodus_block_modulus = 100" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 1" "displacement = -0.05, 0.25, 0.125"
for c in base d2 d1 d12 s2 s0 rn cb cbd1 cbx cb0 m100 m100d; do run_ok $c; done

# Error cases
deck e_nob   vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 7" "displacement = 0.1, 0.0, 0.0"
deck e_nob2  vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2, 5" "displacement = 0.1, 0.0, 0.0"
deck e_ign   vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 3" "displacement = 0.1, 0.0, 0.0"
deck e_conn  vfrad3.gen "2"    "ignore_block_ids = 2" "displace_block_ids = 3" "displacement = 0.1, 0.0, 0.0"
deck e_conn0 vfrad3.gen "2"    "ignore_block_ids = 2" "displace_block_ids = 3" "displacement = 0.0, 0.0, 0.0"
deck e_conn2 vfrad3.gen "2"    "ignore_block_ids = 2" "displace_block_ids = 1" "displacement = 0.1, 0.0, 0.0"
deck e_neg   vfrad3.gen "3, 4" "exodus_block_modulus = -1" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, 0.0, 0.0"
deck e_cb0   cubit.gen  "3, 4" "exodus_block_modulus = 0" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, 0.0, 0.0"
deck e_cbm   cubit.gen  "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 10001" "displacement = 0.1, 0.0, 0.0"
deck e_m100  mod100.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 2" "displacement = 0.1, 0.0, 0.0"
for c in e_nob e_nob2 e_ign e_conn e_conn0 e_conn2 e_neg e_cb0 e_cbm e_m100; do run_bad $c; done

# ---------------------------------------------------------------- geometry checks
python3 - <<'EOF' || fail "geometric checks failed"
import sys, h5py, numpy as np
def load(c):
    f = h5py.File(c + '.nc', 'r')
    d = {k: np.array(f[k]) for k in ('coord', 'xface', 'fnode', 'src_elem')}
    f.close()
    if d['coord'].ndim == 2 and d['coord'].shape[0] == 3 and d['coord'].shape[1] != 3:
        d['coord'] = d['coord'].T
    return d
# vfrad3 element ranges by block index (1-based exodus element numbers)
blk = {1: (1, 296), 2: (297, 360), 3: (361, 512)}
def check(case, ref, disp, blocks, scale=1.0):
    a, b = load(case), load(ref)
    for k in ('xface', 'fnode', 'src_elem'):
        if a[k].shape != b[k].shape or not np.array_equal(a[k], b[k]):
            print(case, ': surface topology differs from', ref); return False
    xf = a['xface'] - a['xface'].min()   # tolerate 0/1-based offsets
    fn = a['fnode']; fn = fn - fn.min()
    nn = a['coord'].shape[0]
    moved = np.zeros(nn, bool)
    for j, e in enumerate(a['src_elem']):
        if any(blk[bb][0] <= e <= blk[bb][1] for bb in blocks):
            moved[fn[xf[j]:xf[j+1]]] = True
    if not moved.any():
        print(case, ': degenerate moved set'); return False
    diff = a['coord'] - b['coord']
    exp = np.where(moved[:, None], np.asarray(disp)[None, :], 0.0)
    err = np.abs(diff - exp).max()
    if err > 1e-10:
        print(case, ': displacement error', err, 'vs', ref); return False
    return True
ok = True
ok &= check('d2', 'base', [0.1, -0.2, 0.3], [2])
ok &= check('d1', 'base', [-0.05, 0.25, 0.125], [1])
ok &= check('d12', 'base', [0.5, 0.5, -0.5], [1, 2])
ok &= check('s2', 's0', [0.1, -0.2, 0.3], [2])
# scale factor sanity: s0 == 2*base
a, b = load('s0'), load('base')
if np.abs(a['coord'] - 2.0 * b['coord']).max() > 1e-12:
    print('coord_scale_factor baseline mismatch'); ok = False
# undisplaced baseline must reproduce mesh coordinates (zero displacement is a no-op)
# compare renumbered / remapped meshes with the reference displaced result
for c, r in (('rn', 'd2'), ('cb', 'd2'), ('cbx', 'd2'), ('cb0', 'd2'), ('m100', 'd2'), ('cbd1', 'd1'), ('m100d', 'd1')):
    a, b = load(c), load(r)
    same = all(a[k].shape == b[k].shape and np.array_equal(a[k], b[k]) for k in ('xface', 'fnode', 'src_elem'))
    if not same or np.abs(a['coord'] - b['coord']).max() > 1e-12:
        print(c, ': result differs from', r); ok = False
sys.exit(0 if ok else 1)
EOF

# base (zero displacement) must match the coordinates of a no-op run on the
# renumbered mesh with a different (zero) displaced block selection
deck z1 vfrad3.gen "3, 4" "ignore_block_ids = 3" "$SYM" "displace_block_ids = 1" "displacement = 0.0, 0.0, 0.0"
run_ok z1
python3 - <<'EOF' || fail "zero-displacement runs disagree"
import h5py, numpy as np
a = np.array(h5py.File('z1.nc','r')['coord']); b = np.array(h5py.File('base.nc','r')['coord'])
raise SystemExit(0 if a.shape == b.shape and np.abs(a-b).max() == 0 else 1)
EOF

echo "all checks passed"
echo PASS
