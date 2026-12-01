#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ -d "$SRC/src/tools/post_processors" ]]; then ROOT="$SRC"
elif [[ -d "$SRC/truchas/src/tools/post_processors" ]]; then ROOT="$SRC/truchas"
else fail "cannot locate Truchas source tree under $SRC"; fi

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

build_write_restart() {
  local S="$1/src" B="$2"
  mkdir -p "$B/danu" "$B/mod" "$B/obj"
  cp "$S"/packages/danu/src/*.c "$S"/packages/danu/src/*.h "$S"/packages/danu/src/*.f90 "$B/danu/" || return 1
  sed -i 's/^ hid_t danu_data_read_int(/ herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings/herr_t danu_data_read_strings/' "$B/danu/dataset.c"
  sed -i 's/^hid_t danu_link_create_/herr_t danu_link_create_/' "$B/danu/link.c"
  sed -i 's/^hid_t mesh_create_coordinates/herr_t mesh_create_coordinates/; s/^herr_t mesh_create_connectivity/hid_t  mesh_create_connectivity/' "$B/danu/mesh.c"
  local f
  for f in attribute dataset error file group h5_error h5_object danu_xdmf_mesh link linked_list memory slab utils mesh \
           non-series_data probes offset output series_data series_group simulation \
           fort_error fort_transpose fort_hid fort_strings fort_file fort_output fort_attribute fort_group fort_mesh \
           fort_sim fort_non-series fort_series-group fort_series-data fort_probes; do
    gcc-11 -O1 -w -DH5_USE_18_API -I"$B/danu" -I"$TPL/include" -I/usr/lib/x86_64-linux-gnu/openmpi/include \
      -c "$B/danu/$f.c" -o "$B/obj/danu_$f.o" || return 1
  done
  local FC="gfortran-11 -O1 -w -ffree-line-length-none -fimplicit-none -fallow-invalid-boz -J$B/mod -I$B/mod -I$S/tools/post_processors"
  $FC -c "$B/danu/module_danu_iface.f90" -o "$B/obj/f_danu_iface.o" || return 1
  $FC -c "$B/danu/module_danu.f90" -o "$B/obj/f_danu.o" || return 1
  for f in truchas/utilities/kinds.F90 truchas/utilities/string_utilities.F90 truchas/utilities/permutations.F90 \
           truchas/exodus/exodus_c_binding.F90 truchas/exodus/exodus_mesh_type.F90 truchas/exodus/exodus_file_type.F90 \
           truchas/exodus/exodus_mesh_io.F90 truchas/grid_mapping/gm_mesh_type.F90 truchas/grid_mapping/grid_mapping_utils.F90 \
           truchas/grid_mapping/hpsort.F90 truchas/grid_mapping/overlap_module.F90 truchas/grid_mapping/grid_mapping_module.F90 \
           tools/post_processors/f90_assert.F90 tools/post_processors/h5out_type.F90 tools/post_processors/mapped_restart.F90 \
           tools/post_processors/write_restart.F90; do
    $FC -c "$S/$f" -o "$B/obj/f_$(basename "$f" .F90).o" || return 1
  done
  OMPI_FC=gfortran-11 OMPI_CC=gcc-11 mpif90 -o "$B/write_restart" "$B"/obj/*.o -L"$TPL/lib" -Wl,-rpath,"$TPL/lib" \
    -lexodus -lnetcdf -ltruchas-hdf5_hl -ltruchas-hdf5 || return 1
}

echo "verify: building write_restart from $ROOT"
build_write_restart "$ROOT" "$SCRATCH/build" > "$SCRATCH/build.log" 2>&1 || { tail -40 "$SCRATCH/build.log"; fail "build of write_restart failed"; }
WR="$SCRATCH/build/write_restart"
[[ -x "$WR" ]] || fail "write_restart not built"

T="$ROOT/test"
HEX_H5="$T/vfrad1/vfrad1_golden/vfrad1.h5"
HEX_EXO="$T/vfrad1/vfrad1.gen"
TET_H5="$T/vfrad1-tet/vfrad1-tet_golden/vfrad1-tet.h5"
TET_EXO="$T/vfrad1-tet/vfrad1-tet.gen"
NC_H5="$T/natural-conv-tet/natural-conv-tet_golden/natural-conv-tet.h5"
NC_EXO="$T/natural-conv-tet/square-7-tet.exo"
for f in "$HEX_H5" "$HEX_EXO" "$TET_H5" "$TET_EXO" "$NC_H5" "$NC_EXO"; do
  [[ -f "$f" ]] || fail "missing fixture $f"
done

W="$SCRATCH/run"; mkdir -p "$W"
run() { # name args...
  local name="$1"; shift
  ( cd "$W" && timeout 300 "$WR" "$@" > "$W/$name.stdout" 2> "$W/$name.stderr" )
  echo $? > "$W/$name.rc"
}
run u_hex -o "$W/u_hex.rst" "$HEX_H5"
run u_tet -o "$W/u_tet.rst" "$TET_H5"
run u_nc  -o "$W/u_nc.rst"  "$NC_H5"
run m_hex_hex -m "$HEX_EXO" -o "$W/m_hex_hex.rst" "$HEX_H5"
run m_tet_tet -m "$TET_EXO" -o "$W/m_tet_tet.rst" "$TET_H5"
run m_nc_nc   -m "$NC_EXO"  -o "$W/m_nc_nc.rst"   "$NC_H5"
run m_hex_tet -m "$TET_EXO" -o "$W/m_hex_tet.rst" "$HEX_H5"
run m_tet_hex -m "$HEX_EXO" -o "$W/m_tet_hex.rst" "$TET_H5"

cat > "$SCRATCH/check.py" <<'PY'
import sys, struct, os
import numpy as np
W = sys.argv[1]
errors = []

def records(path):
    data = open(path, 'rb').read(); i = 0; out = []
    while i < len(data):
        if i + 4 > len(data): raise ValueError('truncated record header')
        n, = struct.unpack('<i', data[i:i+4])
        if n < 0 or i + 8 + n > len(data): raise ValueError('truncated record')
        rec = data[i+4:i+4+n]; m, = struct.unpack('<i', data[i+4+n:i+8+n])
        if m != n: raise ValueError('record marker mismatch')
        out.append(rec); i += 8 + n
    return out

def parse(path):
    R = records(path); k = [0]
    def nxt():
        r = R[k[0]]; k[0] += 1; return r
    d = {}
    d['magic'] = nxt()
    nf = int(np.frombuffer(nxt(), '<i4')[0]); d['features'] = [nxt() for _ in range(nf)]
    nxt()
    d['t'] = np.frombuffer(nxt(), '<f8')[0]; d['dt'] = np.frombuffer(nxt(), '<f8')[0]
    d['cycle'] = int(np.frombuffer(nxt(), '<i4')[0])
    nc = d['ncell'] = int(np.frombuffer(nxt(), '<i4')[0]); nn = d['nnode'] = int(np.frombuffer(nxt(), '<i4')[0])
    d['connect'] = np.array([np.frombuffer(nxt(), '<i4') for _ in range(8)])
    hasb = int(np.frombuffer(nxt(), '<i4')[0])
    if hasb: d['blockid'] = np.frombuffer(nxt(), '<i4')
    d['coord'] = np.array([np.frombuffer(nxt(), '<f8') for _ in range(3)])
    for f in ('rho', 'temp', 'enth'): d[f] = np.frombuffer(nxt(), '<f8')
    for _ in range(10): nxt()
    nm = int(np.frombuffer(nxt(), '<i4')[0])
    d['vof'] = np.array([np.frombuffer(nxt(), '<f8') for _ in range(nm)])
    if k[0] != len(R): raise ValueError('unexpected trailing records')
    assert d['connect'].shape == (8, nc) and d['coord'].shape == (3, nn)
    for f in ('rho', 'temp', 'enth'): assert d[f].shape == (nc,)
    assert d['vof'].shape[1] == nc
    return d

def cellvols(d):
    c = d['connect'] - 1; x = d['coord'].T
    a = np.zeros(c.shape[1])
    tet = c[0] == c[1]
    def tv(i, j, k, l, sel):
        p0, p1, p2, p3 = x[c[i, sel]], x[c[j, sel]], x[c[k, sel]], x[c[l, sel]]
        return np.abs(np.einsum('ij,ij->i', np.cross(p1 - p0, p2 - p0), p3 - p0)) / 6
    if tet.any(): a[tet] = tv(1, 2, 3, 4, tet)
    h = ~tet
    if h.any():
        for q in [(0,1,3,4),(1,2,3,6),(1,4,5,6),(3,4,6,7),(1,3,4,6)]:
            a[h] += tv(*q, h)
    return a

def load(name, mapped):
    rc = int(open(os.path.join(W, name + '.rc')).read().strip())
    path = os.path.join(W, name + '.rst')
    if rc != 0:
        errors.append(f'{name}: write_restart exited with status {rc}'); return None
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        errors.append(f'{name}: restart file missing or empty'); return None
    try:
        return parse(path)
    except Exception as e:
        errors.append(f'{name}: restart file malformed ({e})'); return None

U = {n: load('u_' + n, False) for n in ('hex', 'tet', 'nc')}
if any(v is None for v in U.values()):
    print('\n'.join(errors)); sys.exit(1)

FIELDS = ('rho', 'temp', 'enth')

def same_mesh(name, ref):
    m = load(name, True)
    if m is None: return
    if m['ncell'] != ref['ncell'] or m['nnode'] != ref['nnode']:
        errors.append(f'{name}: cell/node counts differ from target mesh'); return
    if not np.array_equal(m['connect'], ref['connect']):
        errors.append(f'{name}: mesh connectivity in restart file is not the 8-node Truchas form of the target mesh')
    if not np.allclose(m['coord'], ref['coord'], rtol=0, atol=1e-12):
        errors.append(f'{name}: node coordinates differ from target mesh')
    if abs(m['t'] - ref['t']) > 1e-14 or m['cycle'] != ref['cycle']:
        errors.append(f'{name}: header time/cycle wrong')
    for f in FIELDS:
        dmax = np.max(np.abs(m[f] - ref[f]))
        if not dmax <= 1e-9 * max(1.0, np.max(np.abs(ref[f]))):
            errors.append(f'{name}: {f} not reproduced when mapping onto the identical mesh (max diff {dmax:.3e})')
    if m['vof'].shape != ref['vof'].shape or np.max(np.abs(m['vof'] - ref['vof'])) > 1e-9:
        errors.append(f'{name}: volume fractions not reproduced on identical mesh')

def cross_mesh(name, src, dst_ref):
    m = load(name, True)
    if m is None: return
    if m['ncell'] != dst_ref['ncell'] or m['nnode'] != dst_ref['nnode']:
        errors.append(f'{name}: cell/node counts differ from target mesh'); return
    if not np.array_equal(m['connect'], dst_ref['connect']):
        errors.append(f'{name}: mesh connectivity in restart file is not the 8-node Truchas form of the target mesh')
    vm = cellvols(m); vs = cellvols(src)
    for f in FIELDS:
        lo, hi = src[f].min(), src[f].max(); slack = 1e-8 * max(1.0, abs(hi))
        if m[f].min() < lo - slack or m[f].max() > hi + slack:
            errors.append(f'{name}: mapped {f} outside source range [{lo},{hi}]: [{m[f].min()},{m[f].max()}]')
        am = np.dot(vm, m[f]) / vm.sum(); as_ = np.dot(vs, src[f]) / vs.sum()
        if not abs(am - as_) <= 1e-3 * abs(as_):
            errors.append(f'{name}: volume-weighted mean of {f} not preserved ({am} vs {as_})')
    s = m['vof'].sum(axis=0)
    if np.max(np.abs(s - 1.0)) > 1e-8:
        errors.append(f'{name}: mapped volume fractions do not sum to one (max dev {np.max(np.abs(s-1)):.3e})')
    for k in range(m['vof'].shape[0]):
        fm = np.dot(vm, m['vof'][k]); fs = np.dot(vs, src['vof'][k])
        if not abs(fm - fs) <= 2e-3 * max(fs, 1e-30) + 1e-12:
            errors.append(f'{name}: material {k+1} volume not preserved ({fm} vs {fs})')

same_mesh('m_hex_hex', U['hex'])
same_mesh('m_tet_tet', U['tet'])
same_mesh('m_nc_nc', U['nc'])
cross_mesh('m_hex_tet', U['hex'], U['tet'])
cross_mesh('m_tet_hex', U['tet'], U['hex'])

for name in ('m_tet_tet', 'm_nc_nc', 'm_hex_tet'):
    p = os.path.join(W, name)
    txt = open(p + '.stderr', errors='replace').read() + open(p + '.stdout', errors='replace').read()
    if 'target mesh contains degenerate hex elements' in txt:
        errors.append(f'{name}: degenerate-hex warning emitted for a pure tetrahedral target mesh')

if errors:
    print('\n'.join(errors)); sys.exit(1)
print('all mapped-restart checks passed')
PY

python3 "$SCRATCH/check.py" "$W" || fail "behavioural checks failed"
echo PASS
