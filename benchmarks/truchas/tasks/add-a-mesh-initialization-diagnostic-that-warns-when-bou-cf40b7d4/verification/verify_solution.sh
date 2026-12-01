#!/bin/bash
# Hidden verifier: boundary-face side-set coverage diagnostic (Truchas, issue #115).
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
NCGEN="$TPL/bin/ncgen"
[[ -x "$NCGEN" ]] || NCGEN=$(command -v ncgen || true)
[[ -n "$NCGEN" ]] || fail "ncgen not found"

############################################################################
# 1. Build (copy of the tree + compatibility patches for this toolchain).
#    The stock configure-truchas.sh helper cannot configure this 2016-era
#    revision, so configure the copy directly with cmake.
############################################################################
S="$SCRATCH/src"; B="$SCRATCH/build"
mkdir -p "$S" "$B"
tar -C "$SRC" --exclude=.git -cf - . | tar -C "$S" -xf -

sed -i 's/search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)/set(EXODUS_VERSION 800)/' "$S/cmake/Modules/FindExodus.cmake"
sed -i 's/find_library(EXODUS_LIBRARY exoIIv2c)/find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)/' "$S/cmake/Modules/FindExodus.cmake"
sed -i 's|set(PETACA_MODULE_DIR ${PETACA_MODULE_DIR}/include)|set(PETACA_MODULE_DIR ${PETACA_MODULE_DIR}/lib)|' "$S/cmake/Modules/FindPETACA.cmake"
[[ -f "$S/src/truchas/ustruc/ustruc_gv1_type.F90" ]] && sed -i 's/#idef/#ifdef/' "$S/src/truchas/ustruc/ustruc_gv1_type.F90"
D="$S/src/packages/danu/src"
sed -i -E 's/^( ?)hid_t( danu_data_read_int\()/\1herr_t\2/; s/^hid_t( danu_data_read_strings2?\()/herr_t\1/' "$D/dataset.c"
sed -i -E 's/^hid_t( danu_link_create_(soft|hard|external)\()/herr_t\1/' "$D/link.c"
sed -i -E 's/^hid_t( mesh_create_coordinates\()/herr_t\1/; s/^herr_t( mesh_create_connectivity\()/hid_t\1/' "$D/mesh.c"
# gfortran-11 ICE workaround for the any_mesh(<pointer>) structure constructor.
python3 - "$S/src/truchas/distributed_mesh/mesh_manager.F90" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s2 = re.sub(r"\bany_mesh\(\s*(\w+)\s*\)", r"any_mesh_box__(\1)", s)
if s2 != s:
    fn = ("\n  function any_mesh_box__(m) result(b)\n    class(*), target, intent(in) :: m\n"
          "    type(any_mesh) :: b\n    b%mesh => m\n  end function any_mesh_box__\n\n")
    i = s2.rfind("end module")
    s2 = s2[:i] + fn + s2[i:]
open(p, 'w').write(s2)
PY

FAKE="$SCRATCH/fakebin"; mkdir -p "$FAKE"
printf '#!/bin/sh\necho "SWIG Version 2.0.4"\n' > "$FAKE/swig"; chmod +x "$FAKE/swig"
NUMPY_INC=$(python3 -c "import numpy;print(numpy.get_include())" 2>/dev/null || echo /usr/include)
PYVER=$(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])')

echo "configuring..."
cmake -S "$S" -B "$B" -G "Unix Makefiles" -Wno-dev \
  -C "$S/config/gcc-parallel-opt.cmake" \
  -D TRUCHAS_TPL_DIR="$TPL" -D CMAKE_INSTALL_PREFIX="$SCRATCH/install" \
  -D CMAKE_C_COMPILER=gcc-11 -D CMAKE_CXX_COMPILER=g++-11 -D CMAKE_Fortran_COMPILER=gfortran-11 \
  -D CMAKE_C_FLAGS="-I$TPL/include -DH5_USE_18_API" \
  -D CMAKE_Fortran_FLAGS="-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" \
  -D PYTHON_LIBRARY=/usr/lib/x86_64-linux-gnu/libpython$PYVER.so.1.0 -D PYTHON_INCLUDE_DIR=/usr/include/python$PYVER \
  -D HYPRE_VERSION=2.6.0 -D NUMPY_VERSION=1.0 -D NUMPY_INCLUDE_DIRS="$NUMPY_INC" \
  -D HDF5_C_COMPILER_NO_INTERROGATE=TRUE -D HDF5_hdf5_LIBRARY_RELEASE="$TPL/lib/libtruchas-hdf5.so" \
  -D HDF5_hdf5_hl_LIBRARY_RELEASE="$TPL/lib/libtruchas-hdf5_hl.so" -D HDF5_C_INCLUDE_DIR="$TPL/include" \
  -D HDF5_IS_PARALLEL=TRUE -D SWIG_EXECUTABLE="$FAKE/swig" -D SWIG_DIR="$SCRATCH" -D ENABLE_Python=OFF \
  > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }

echo "building..."
make -C "$B" -j"$(getconf _NPROCESSORS_ONLN)" truchas_exe > "$SCRATCH/build.log" 2>&1 || {
  grep -E "Error|error" "$SCRATCH/build.log" | grep -v -E "Preprocessing|Processing" | tail -40
  fail "build failed"; }
BIN=$(ls "$B"/src/truchas/t-* 2>/dev/null | head -1 || true)
[[ -n "$BIN" && -x "$BIN" ]] || fail "truchas executable not found"
echo "built $BIN"

############################################################################
# 2. Generate meshes, run truchas, and check the diagnostic.
############################################################################
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 OMPI_MCA_rmaps_base_oversubscribe=1

rc=0
python3 - "$BIN" "$NCGEN" "$SCRATCH/runs" <<'PY' || rc=$?
import os, re, sys, subprocess, itertools

BIN, NCGEN, RUNS = sys.argv[1:4]
os.makedirs(RUNS, exist_ok=True)

# Exodus HEX8 local side numbering: 1:y-, 2:x+, 3:y+, 4:x-, 5:z-, 6:z+
SIDE_DIR = {1: (1, -1), 2: (0, +1), 3: (1, +1), 4: (0, -1), 5: (2, -1), 6: (2, +1)}

def box(nx, ny, nz, h, block_of):
    nid = lambda i, j, k: 1 + i + (nx + 1) * (j + (ny + 1) * k)
    X, Y, Z = [], [], []
    for k in range(nz + 1):
        for j in range(ny + 1):
            for i in range(nx + 1):
                X.append(h[0] * i); Y.append(h[1] * j); Z.append(h[2] * k)
    cells = {}
    for k in range(nz):
        for j in range(ny):
            for i in range(nx):
                cells[(i, j, k)] = (block_of(i, j, k),
                    [nid(i, j, k), nid(i+1, j, k), nid(i+1, j+1, k), nid(i, j+1, k),
                     nid(i, j, k+1), nid(i+1, j, k+1), nid(i+1, j+1, k+1), nid(i, j+1, k+1)])
    return (X, Y, Z), cells

def face_centroid(c, s, h):
    ctr = [h[d] * (c[d] + 0.5) for d in range(3)]
    d, sg = SIDE_DIR[s]
    ctr[d] = h[d] * (c[d] + (1 if sg > 0 else 0))
    return tuple(ctr)

def write_exo(path, coords, cells, sidesets):
    X, Y, Z = coords
    blocks = sorted(set(b for b, _ in cells.values()))
    order = []
    for b in blocks:
        order += [c for c in sorted(cells) if cells[c][0] == b]
    eidx = {c: n + 1 for n, c in enumerate(order)}
    L = ['netcdf mesh {', 'dimensions:', ' len_string = 33 ;', ' len_line = 81 ;', ' four = 4 ;',
         ' time_step = UNLIMITED ;', ' num_dim = 3 ;', ' num_nodes = %d ;' % len(X),
         ' num_elem = %d ;' % len(cells), ' num_el_blk = %d ;' % len(blocks)]
    if sidesets: L.append(' num_side_sets = %d ;' % len(sidesets))
    for n, (sid, sides) in enumerate(sidesets, 1):
        L.append(' num_side_ss%d = %d ;' % (n, len(sides)))
    for n, b in enumerate(blocks, 1):
        L.append(' num_el_in_blk%d = %d ;' % (n, sum(1 for v in cells.values() if v[0] == b)))
        L.append(' num_nod_per_el%d = 8 ;' % n)
    L += ['variables:', ' double time_whole(time_step) ;', ' char coor_names(num_dim, len_string) ;',
          ' int eb_status(num_el_blk) ;', ' int eb_prop1(num_el_blk) ;', '  eb_prop1:name = "ID" ;']
    if sidesets:
        L += [' int ss_status(num_side_sets) ;', ' int ss_prop1(num_side_sets) ;', '  ss_prop1:name = "ID" ;']
        for n in range(1, len(sidesets) + 1):
            L += [' int elem_ss%d(num_side_ss%d) ;' % (n, n), ' int side_ss%d(num_side_ss%d) ;' % (n, n)]
    for n in range(1, len(blocks) + 1):
        L += [' int connect%d(num_el_in_blk%d, num_nod_per_el%d) ;' % (n, n, n),
              '  connect%d:elem_type = "HEX8" ;' % n]
    L += [' double coordx(num_nodes) ;', ' double coordy(num_nodes) ;', ' double coordz(num_nodes) ;', '',
          '// global attributes:', ' :api_version = 4.98f ;', ' :version = 4.98f ;',
          ' :floating_point_word_size = 8 ;', ' :file_size = 1 ;', ' :title = "verify" ;', 'data:',
          ' coor_names = "x", "y", "z" ;', ' eb_status = %s ;' % ', '.join('1' for _ in blocks),
          ' eb_prop1 = %s ;' % ', '.join(map(str, blocks))]
    if sidesets:
        L.append(' ss_status = %s ;' % ', '.join('1' for _ in sidesets))
        L.append(' ss_prop1 = %s ;' % ', '.join(str(s[0]) for s in sidesets))
        for n, (sid, sides) in enumerate(sidesets, 1):
            L.append(' elem_ss%d = %s ;' % (n, ', '.join(str(eidx[c]) for c, s in sides)))
            L.append(' side_ss%d = %s ;' % (n, ', '.join(str(s) for c, s in sides)))
    for n, b in enumerate(blocks, 1):
        L.append(' connect%d = %s ;' % (n, ', '.join(str(v) for c in order if cells[c][0] == b for v in cells[c][1])))
    for nm, a in (('coordx', X), ('coordy', Y), ('coordz', Z)):
        L.append(' %s = %s ;' % (nm, ', '.join(repr(v) for v in a)))
    L.append('}')
    open(path + '.cdl', 'w').write('\n'.join(L) + '\n')
    subprocess.check_call([NCGEN, '-k', 'classic', '-o', path, path + '.cdl'])

def expected_unassigned(dims, h, cells, sidesets, gap_blocks):
    inset = set((c, s) for _, sides in sidesets for (c, s) in sides)
    out = []
    for c, (b, _) in sorted(cells.items()):
        if b in gap_blocks: continue
        for s, (d, sg) in SIDE_DIR.items():
            nb = list(c); nb[d] += sg; nb = tuple(nb)
            if nb in cells:
                if cells[nb][0] in gap_blocks: continue   # link face
                continue                                  # interior face
            if (c, s) in inset: continue
            out.append(face_centroid(c, s, h))
    return out

DECK = """Boundary side set diagnostic check

&MESH
  mesh_file = '{mesh}'
{extra}/

&OUTPUTS
  output_t = 0.0, 1.0
  output_dt = 1.0
/

&PHYSICS
  heat_transport = .false.
  fluid_flow = .false.
/

&NUMERICS
  dt_init = 1.0
  dt_min  = 1.0e-7
  dt_max  = 1.0
/

{bodies}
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
BODY = """&BODY
  surface_name = 'from mesh file'
  mesh_material_number = {b}
  material_number = 1
  temperature = 1.0
/
"""

NUM = re.compile(r'[-+]?(?:\d+\.\d*|\.\d+|\d+)(?:[eEdD][-+]?\d+)?')
INT = re.compile(r'(?<![\w.+-])\d+(?![\w.])')

def analyze(log):
    lines = log.splitlines()
    try:
        i0 = next(i for i, l in enumerate(lines) if 'Initializing mesh "MAIN"' in l)
        i1 = next(i for i, l in enumerate(lines) if i > i0 and 'Mesh "MAIN" initialized' in l)
    except StopIteration:
        return None
    sec = lines[i0 + 1:i1]
    widx = [i for i, l in enumerate(sec) if l.lstrip().startswith('Warning:')]
    if not widx:
        return {'warn': False}
    w = widx[0]
    m = INT.search(sec[w][sec[w].index('Warning:') + 8:])
    count = int(m.group(0)) if m else None
    cents = []
    for l in sec[w + 1:]:
        toks = NUM.findall(l)
        if len(toks) == 3:
            cents.append(tuple(float(t.replace('d', 'e').replace('D', 'e')) for t in toks))
    return {'warn': True, 'count': count, 'cents': cents}

def close(a, b):
    return all(abs(x - y) <= 1e-4 * max(1.0, abs(y)) for x, y in zip(a, b))

failures = []

def run_case(name, dims, h, block_of, sidesets_fn, gap_blocks, nps):
    nx, ny, nz = dims
    coords, cells = box(nx, ny, nz, h, block_of)
    sidesets = sidesets_fn(cells)
    exp = expected_unassigned(dims, h, cells, sidesets, gap_blocks)
    blocks = sorted(set(b for b, _ in cells.values()) - set(gap_blocks))
    extra = ('  gap_element_blocks = %s\n' % ' '.join(map(str, gap_blocks))) if gap_blocks else ''
    for np_ in nps:
        d = os.path.join(RUNS, '%s-np%d' % (name, np_)); os.makedirs(d)
        write_exo(os.path.join(d, 'mesh.g'), coords, cells, sidesets)
        open(os.path.join(d, 'case.inp'), 'w').write(
            DECK.format(mesh='mesh.g', extra=extra, bodies=''.join(BODY.format(b=b) for b in blocks)))
        try:
            p = subprocess.run(['mpirun', '--oversubscribe', '-np', str(np_), BIN, 'case.inp'],
                               cwd=d, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
            log = p.stdout.decode(errors='replace')
        except subprocess.TimeoutExpired:
            failures.append('%s np=%d: timeout' % (name, np_)); continue
        tag = '%s np=%d' % (name, np_)
        r = analyze(log)
        if r is None:
            failures.append('%s: mesh initialization did not complete' % tag)
            print(log[-3000:]); continue
        if not exp:
            if r['warn']:
                failures.append('%s: unexpected warning during mesh initialization' % tag)
            else:
                print('%s: OK (no warning, as expected)' % tag)
            continue
        if not r['warn']:
            failures.append('%s: expected warning for %d unassigned faces, none found' % (tag, len(exp))); continue
        if r['count'] != len(exp):
            failures.append('%s: reported count %s, expected %d' % (tag, r['count'], len(exp))); continue
        want = min(len(exp), 10)
        cents = r['cents']
        if len(cents) != want:
            failures.append('%s: %d centroid lines, expected %d' % (tag, len(cents), want)); continue
        bad = [c for c in cents if not any(close(c, e) for e in exp)]
        if bad:
            failures.append('%s: centroid(s) %s are not centroids of unassigned faces' % (tag, bad)); continue
        dup = any(close(a, b) for a, b in itertools.combinations(cents, 2))
        if dup:
            failures.append('%s: duplicate centroids reported' % tag); continue
        print('%s: OK (count %d, %d centroids)' % (tag, len(exp), len(cents)))

def sides_where(cells, side, pred, skip=()):
    d, sg = SIDE_DIR[side]
    out = []
    for c, (b, _) in sorted(cells.items()):
        if b in skip: continue
        nb = list(c); nb[d] += sg
        if tuple(nb) in cells: continue
        if pred(c): out.append((c, side))
    return out

ALL = lambda c: True

# Case A: complete coverage (with overlapping sets) -> no warning.
run_case('complete', (4, 3, 2), (0.5, 0.25, 0.4), lambda i, j, k: 1,
         lambda cells: [(10, sides_where(cells, 4, ALL)), (20, sides_where(cells, 2, ALL)),
                        (30, sides_where(cells, 1, ALL)), (40, sides_where(cells, 3, ALL)),
                        (50, sides_where(cells, 5, ALL)), (60, sides_where(cells, 6, ALL)),
                        (70, sides_where(cells, 6, lambda c: c[0] < 2) + sides_where(cells, 2, lambda c: c[1] == 0))],
         (), (1, 3))

# Case B: many unassigned faces (> 10) -> count + exactly 10 centroids.
run_case('partial', (5, 4, 3), (0.2, 0.25, 0.5), lambda i, j, k: 1,
         lambda cells: [(1, sides_where(cells, 4, ALL)), (2, sides_where(cells, 1, ALL)),
                        (3, sides_where(cells, 5, lambda c: c[0] < 3)),
                        (4, sides_where(cells, 2, lambda c: c[1] < 2)),
                        (5, sides_where(cells, 4, lambda c: c[2] == 0))],
         (), (1, 3, 4))

# Case C: gap element block -> link faces are not reported; few (< 10) unassigned faces.
GAP = 9
blk = lambda i, j, k: GAP if i == 3 else 1
run_case('gap-partial', (6, 2, 2), (0.25, 0.5, 0.5), blk,
         lambda cells: [(1, sides_where(cells, 4, ALL, (GAP,))),
                        (2, sides_where(cells, 1, ALL, (GAP,))),
                        (3, sides_where(cells, 3, ALL, (GAP,))),
                        (4, sides_where(cells, 5, ALL, (GAP,))),
                        (5, sides_where(cells, 6, lambda c: not (c[0] < 2 and c[1] == 0), (GAP,)))],
         (GAP,), (1, 3))

# Case D: gap element block, otherwise complete coverage -> no warning.
run_case('gap-complete', (6, 2, 2), (0.25, 0.5, 0.5), blk,
         lambda cells: [(1, sides_where(cells, 4, ALL, (GAP,))), (6, sides_where(cells, 2, ALL, (GAP,))),
                        (2, sides_where(cells, 1, ALL, (GAP,))),
                        (3, sides_where(cells, 3, ALL, (GAP,))),
                        (4, sides_where(cells, 5, ALL, (GAP,))),
                        (5, sides_where(cells, 6, ALL, (GAP,)))],
         (GAP,), (1, 3))

if failures:
    print('\n'.join(failures))
    sys.exit(1)
PY
[[ $rc -eq 0 ]] || fail "diagnostic checks failed"
echo PASS
