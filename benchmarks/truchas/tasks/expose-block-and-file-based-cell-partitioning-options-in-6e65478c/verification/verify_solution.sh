#!/bin/bash
# Hidden verifier: EM (ALTMESH) mesh partitioning options.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
fail() { echo "$*"; echo FAIL; exit 1; }
[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas source tree at $SRC"
[[ -d "$SRC/test/em2" ]] || fail "test/em2 missing from source tree"

mkdir -p "$SCRATCH/tools"
cat > "$SCRATCH/tools/compat_build.sh" <<'__COMPAT__'
#!/bin/bash
# usage: compat_build.sh SRC_TREE WORKDIR   -> prints path of truchas executable on last line
set -euo pipefail
SRC_IN="$1"; WORK="$2"
mkdir -p "$WORK"
CSRC="$WORK/src"; CBLD="$WORK/build"; CINS="$WORK/install"; SHIM="$WORK/shim"
rm -rf "$CSRC"; mkdir -p "$CSRC" "$SHIM"
tar -C "$SRC_IN" --exclude=./.git --exclude=./tpl -cf - . | tar -C "$CSRC" -xf -
cat > "$SHIM/netcdf.F90" <<'EOF'
module netcdf
  implicit none
  integer, parameter :: NF90_NOERR=0, NF90_NOWRITE=0, NF90_WRITE=1, NF90_CLOBBER=0, &
      NF90_64BIT_OFFSET=512, NF90_INT=4, NF90_FLOAT=5, NF90_DOUBLE=6, NF90_UNLIMITED=0
contains
  function nf90_strerror(s) result(m)
    integer, intent(in) :: s
    character(80) :: m
    m = 'netcdf fortran interface unavailable'
  end function
  integer function nf90_create(path, cmode, ncid)
    character(*), intent(in) :: path
    integer, intent(in) :: cmode
    integer, intent(out) :: ncid
    ncid = -1; nf90_create = -1
  end function
  integer function nf90_open(path, mode, ncid)
    character(*), intent(in) :: path
    integer, intent(in) :: mode
    integer, intent(out) :: ncid
    ncid = -1; nf90_open = -1
  end function
  integer function nf90_close(ncid)
    integer, intent(in) :: ncid
    nf90_close = -1
  end function
  integer function nf90_enddef(ncid)
    integer, intent(in) :: ncid
    nf90_enddef = -1
  end function
  integer function nf90_redef(ncid)
    integer, intent(in) :: ncid
    nf90_redef = -1
  end function
  integer function nf90_def_dim(ncid, name, len, dimid)
    integer, intent(in) :: ncid, len
    character(*), intent(in) :: name
    integer, intent(out) :: dimid
    dimid = -1; nf90_def_dim = -1
  end function
  integer function nf90_def_var(ncid, name, xtype, dimids, varid)
    integer, intent(in) :: ncid, xtype
    character(*), intent(in) :: name
    integer, intent(in) :: dimids(..)
    integer, intent(out) :: varid
    varid = -1; nf90_def_var = -1
  end function
  integer function nf90_inq_dimid(ncid, name, dimid)
    integer, intent(in) :: ncid
    character(*), intent(in) :: name
    integer, intent(out) :: dimid
    dimid = -1; nf90_inq_dimid = -1
  end function
  integer function nf90_inq_varid(ncid, name, varid)
    integer, intent(in) :: ncid
    character(*), intent(in) :: name
    integer, intent(out) :: varid
    varid = -1; nf90_inq_varid = -1
  end function
  integer function nf90_inquire_dimension(ncid, dimid, name, len)
    integer, intent(in) :: ncid, dimid
    character(*), intent(out), optional :: name
    integer, intent(out), optional :: len
    if (present(len)) len = 0
    nf90_inquire_dimension = -1
  end function
  integer function nf90_get_var(ncid, varid, values, start, count)
    integer, intent(in) :: ncid, varid
    type(*), intent(inout) :: values(..)
    integer, intent(in), optional :: start(:), count(:)
    nf90_get_var = -1
  end function
  integer function nf90_put_var(ncid, varid, values, start, count)
    integer, intent(in) :: ncid, varid
    type(*), intent(in) :: values(..)
    integer, intent(in), optional :: start(:), count(:)
    nf90_put_var = -1
  end function
end module
EOF
( cd "$SHIM" && gfortran-11 -shared -fPIC netcdf.F90 -o libnetcdff.so )
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
cat > "$CSRC/config/linux-gcc.cmake" <<EOF
set(ENABLE_MPI YES CACHE BOOL "")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -std=legacy -fallow-invalid-boz -I$TPL/lib" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -fcommon -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-int-conversion" CACHE STRING "")
set(EXODUS_LIBRARY $TPL/lib/libexodus.so CACHE FILEPATH "")
set(NETCDF_Fortran_INCLUDE_DIR $SHIM CACHE PATH "")
set(NETCDF_Fortran_LIBRARY $SHIM/libnetcdff.so CACHE FILEPATH "")
set(ENABLE_Python OFF CACHE BOOL "" FORCE)
EOF
CSRC="$CSRC" TPL="$TPL" python3 - <<'EOF'
import os, re
src = os.environ['CSRC']; tpl = os.environ['TPL']
def edit(rel, fn):
    p = os.path.join(src, rel)
    s = open(p).read(); t = fn(s)
    open(p, 'w').write(t)
def top(s):
    s = s.replace('find_package(HYPRE 2.6.0 EXACT)', 'find_package(HYPRE)')
    s = re.sub(r'^find_package\(PythonLibs REQUIRED\)', '#', s, flags=re.M)
    s = re.sub(r'^find_package\(NumPy\)', '#', s, flags=re.M)
    s = re.sub(r'^find_package\(SWIG\)', 'set(SWIG_FOUND TRUE)\nset(SWIG_VERSION 2.0.4)', s, flags=re.M)
    s = s.replace('find_package(HDF5 "1.8.8" COMPONENTS C HL)',
        'set(HDF5_FOUND TRUE)\nset(HDF5_IS_PARALLEL TRUE)\n'
        'set(HDF5_LIBRARIES %s/lib/libtruchas-hdf5.so)\nset(HDF5_HL_LIBRARIES %s/lib/libtruchas-hdf5_hl.so)\n'
        'set(HDF5_C_LIBRARIES ${HDF5_LIBRARIES})\nset(HDF5_INCLUDE_DIRS %s/include)\nset(HDF5_HL_FOUND TRUE)' % (tpl, tpl, tpl))
    s = s.replace('find_package(Exodus "514")', 'find_package(Exodus)')
    s = re.sub(r'^add_subdirectory\(test\)', '#', s, flags=re.M)
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\((python|tools)\)', '#', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: re.sub(r'set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)', s))
d = 'src/packages/danu/src/'
def rettype(names):
    def f(s):
        for n in names:
            s = re.sub(r'^(\s*)hid_t(\s+%s\s*\()' % n, r'\1herr_t\2', s, flags=re.M)
        return s
    return f
edit(d+'dataset.c', rettype(['danu_data_read_int', 'danu_data_read_strings', 'danu_data_read_strings2']))
edit(d+'link.c', rettype(['danu_link_create_soft', 'danu_link_create_hard', 'danu_link_create_external']))
edit(d+'mesh.c', rettype(['mesh_create_coordinates']))
edit(d+'danu_mesh.h', rettype(['mesh_create_connectivity']))
edit('src/truchas/ustruc/ustruc_gv1_type.F90', lambda s: re.sub(r'^#idef', '#ifdef', s, flags=re.M))
# gfortran-11 ICE workaround: structure constructor of any_mesh with a class(*) pointer component
def mm(s):
    s = re.sub(r'\bany_mesh\(\s*(\w+)\s*\)', r'compat_box_mesh(\1)', s)
    s = re.sub(r'(\n[ \t]*end[ \t]+module[ \t]+mesh_manager)',
        '\n  function compat_box_mesh(m) result(b)\n    class(*), target, intent(in) :: m\n'
        '    type(any_mesh) :: b\n    b%mesh => m\n  end function compat_box_mesh\n\\1', s, flags=re.I)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
EOF
export TRUCHAS_SOURCE_DIR="$CSRC" TRUCHAS_BUILD_DIR="$CBLD" TRUCHAS_INSTALL_DIR="$CINS"
rm -rf "$CBLD"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$WORK/build0.log" 2>&1 || { tail -40 "$WORK/build0.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1 || { grep -B2 -A12 -E 'FAILED|Error' "$WORK/build.log" | head -150 >&2; exit 1; }
exe=$(ls "$CBLD"/src/truchas/t-* 2>/dev/null | head -1)
[[ -x "$exe" ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
__COMPAT__
cat > "$SCRATCH/tools/driver.py" <<'__DRIVER__'
import os, sys, re, json, subprocess, shutil
import numpy as np, h5py

EXE, CASES, MODE = sys.argv[1], sys.argv[2], sys.argv[3]   # MODE: dump | check
REF = json.loads(os.environ.get('VERIFY_REF', '{}'))
NP = 4
NCELL_TET = 570

BASE = open(os.path.join(CASES, 'base.inp')).read()

def deck(extra):
    return BASE.replace("altmesh_coordinate_scale_factor = 0.01",
                        "altmesh_coordinate_scale_factor = 0.01\n" + extra)

def write_part(path, vals, per_line=7):
    with open(path, 'w') as f:
        for i in range(0, len(vals), per_line):
            f.write(' '.join(str(v) for v in vals[i:i+per_line]) + '\n')

def run(name, extra, files=None):
    d = os.path.join(CASES, name)
    if os.path.exists(d): shutil.rmtree(d)
    os.makedirs(d)
    for g in ('em-qcyl-hex.gen', 'em-qcyl-tet.gen'):
        os.symlink(os.path.join(CASES, g), os.path.join(d, g))
    for fn, vals in (files or {}).items():
        write_part(os.path.join(d, fn), vals)
    open(os.path.join(d, 'case.inp'), 'w').write(deck(extra))
    # run from the parent directory so that relative paths must be resolved against the input dir
    p = subprocess.run(['mpirun', '--oversubscribe', '-np', str(NP), EXE, os.path.join(name, 'case.inp')],
                       cwd=CASES, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
    log = p.stdout.decode(errors='replace')
    open(os.path.join(d, 'run.log'), 'w').write(log)
    return p.returncode, log, os.path.join(d, 'case_output', 'case.h5')

def alt_tables(log):
    i = log.find('Initializing mesh "ALT"')
    if i < 0: return None
    j = log.find('Mesh "ALT" initialized', i)
    seg = log[i:j if j > 0 else None]
    rows = []
    for line in seg.splitlines():
        m = re.match(r'^\s*(\d+)\|((?:\s+\d+)+)\s*$', line)
        if m: rows.append([int(m.group(1))] + [int(x) for x in m.group(2).split()])
    return rows

def joule(h5):
    out = {}
    with h5py.File(h5, 'r') as f:
        sd = f['Simulations/MAIN/Series Data']
        for k in sd:
            g = sd[k]
            if 'Joule_P' in g:
                out[int(g.attrs['cycle'][0])] = np.array(g['Joule_P'][()], dtype=float)
    return out

CYCLES = (0, 5, 16)

# partition vectors
file0 = [(i // 50) % 4 for i in range(NCELL_TET)]                       # 0-based, interleaved
file1 = [1]*300 + [2]*150 + [3]*100 + [4]*(NCELL_TET-550)               # 1-based, very unequal

POS = {
  'default': ("", None),
  'chaco':   ("  partitioner = 'chaco'", None),
  'block':   ("  partitioner = 'block'", None),
  'file0':   ("  partitioner = 'file'\n  partition_file = 'cells.part'", {'cells.part': file0}),
  'file0x':  ("  partitioner = 'file'\n  partition_file = 'cells.part'\n  first_partition = 0", {'cells.part': file0}),
  'file1':   ("  partitioner = 'file'\n  partition_file = 'cells.part'\n  first_partition = 1", {'cells.part': file1}),
}
NEG = {
  'bad_partitioner':  ("  partitioner = 'metis-ish'", None),
  'no_partfile':      ("  partitioner = 'file'", None),
  'missing_partfile': ("  partitioner = 'file'\n  partition_file = 'does-not-exist.part'", None),
  'bad_first':        ("  partitioner = 'file'\n  partition_file = 'cells.part'\n  first_partition = 2", {'cells.part': [p+2 for p in file0]}),
  'out_of_range':     ("  partitioner = 'file'\n  partition_file = 'cells.part'", {'cells.part': [p+1 for p in file0]}),
  'short_file':       ("  partitioner = 'file'\n  partition_file = 'cells.part'", {'cells.part': file0[:400]}),
}

fails = []
res = {}
for name, (extra, files) in POS.items():
    rc, log, h5 = run(name, extra, files)
    if rc != 0 or not os.path.exists(h5):
        fails.append('%s: run failed (exit %d)' % (name, rc))
        tail = '\n'.join(log.splitlines()[-15:]); print('---- %s log tail ----\n%s' % (name, tail))
        continue
    res[name] = (alt_tables(log), joule(h5))
    print('%s: ran OK' % name)

if MODE == 'dump':
    out = {'tables': {k: v[0] for k, v in res.items()},
           'joule_sorted': {str(c): np.sort(res['default'][1][c]).tolist() for c in CYCLES}}
    print('REFJSON=' + json.dumps(out))
    sys.exit(0)

def reduce_tab(t):
    if not t: return None
    prof = [r[4] for r in t if len(r) == 5]
    comm = [r[-1] for r in t if len(r) == 9]
    if len(prof) != NP or len(comm) != NP: return None
    return prof, comm

def same_tables(a, b):
    a, b = reduce_tab(a), reduce_tab(b)
    return a is not None and a == b

ref_tab = REF['tables']
for name in res:
    tab, J = res[name]
    exp = ref_tab['default'] if name in ('default', 'chaco') else ref_tab['file0'] if name == 'file0x' else ref_tab[name]
    if not same_tables(tab, exp):
        fails.append('%s: EM mesh partition does not match the expected partitioning' % name)
        print('  got', reduce_tab(tab)); print('  exp', reduce_tab(exp))
    else:
        print('%s: EM mesh partition OK' % name)

if 'default' in res:
    Jd = res['default'][1]
    for c in CYCLES:
        if c not in Jd:
            fails.append('default: Joule_P missing for cycle %d' % c); continue
        ref = np.array(REF['joule_sorted'][str(c)])
        got = np.sort(Jd[c])
        if got.shape != ref.shape or np.max(np.abs(got-ref)/np.abs(ref)) > 1e-6:
            fails.append('default: Joule heat at cycle %d differs from reference' % c)
    for name in res:
        if name == 'default': continue
        J = res[name][1]
        for c in CYCLES:
            if c not in J or J[c].shape != Jd[c].shape:
                fails.append('%s: Joule_P missing/wrong shape at cycle %d' % (name, c)); continue
            err = np.max(np.abs(J[c]-Jd[c])/np.abs(Jd[c]))
            if err > 1e-6:
                fails.append('%s: Joule heat at cycle %d differs (max rel err %.3e)' % (name, c, err))
        print('%s: Joule heat checked' % name)

for name, (extra, files) in NEG.items():
    rc, log, h5 = run(name, extra, files)
    started = ('Computing the Joule heat' in log) or re.search(r'truchas terminated normally', log, re.I) is not None
    if rc == 0 or started:
        fails.append('%s: invalid input was not rejected with a fatal error (exit %d)' % (name, rc))
    else:
        print('%s: rejected OK' % name)

for f in fails: print('FAILURE: ' + f)
sys.exit(1 if fails else 0)
__DRIVER__
export VERIFY_REF='{"tables":{"default":[[1,105,435,559,228],[2,83,348,451,185],[3,80,328,420,171],[4,69,278,353,143],[1,35,70,156,279,207,352,86,142],[2,31,52,101,247,113,338,42,143],[3,22,58,70,258,78,342,29,142],[4,23,46,43,235,21,332,0,143]],"block":[[1,133,525,659,265],[2,101,418,535,218],[3,114,430,526,208],[4,75,289,357,142],[1,47,86,215,310,290,369,122,143],[2,31,70,136,282,180,355,75,143],[3,73,41,206,224,201,325,66,142],[4,46,29,86,203,42,315,0,142]],"file0":[[1,195,809,1041,425],[2,162,602,723,282],[3,121,427,504,195],[4,92,295,326,120],[1,83,112,444,365,635,406,275,150],[2,101,61,329,273,361,362,132,150],[3,81,40,187,240,157,347,45,150],[4,79,13,154,141,77,249,0,120]],"file1":[[1,204,852,1100,450],[2,112,428,528,210],[3,66,249,304,120],[4,18,53,56,20],[1,44,160,238,614,344,756,150,300],[2,68,44,190,238,184,344,60,150],[3,44,22,101,148,79,225,20,100],[4,18,0,34,19,17,39,0,20]]},"joule_sorted":{"0":[633.374554141,2546.11217695,2548.41060649,4036.43671461,6493.20256086,6496.72100124,7474.69399788,7482.58144079,10205.8077599,12552.8478052,12553.8377622,13035.8741764,13051.0817099,14935.6160926,14953.9693338,18442.0713546,20795.48499,20800.6821698,20937.2283915,20948.5099273,22047.7021103,22064.8754246,24139.5510423,24147.0726153,27475.7332358,31269.695289,31280.7840668,31300.9878932,31320.7904104,31705.6630823,31723.2083149,32478.4503868,32485.9230279,33653.5709979,33656.4531159,40402.697447,40402.7060191,40402.7135066,40402.7149978,40402.7163473,40402.7184639,40402.7319201,40402.7352502,40402.7661155,40402.7698218,47115.5260652,47115.5296164,47115.5402676,47115.5414618,47115.5433591,47115.5444732,47115.5649427,47115.5671594,47115.5977905,47115.599434,54345.0588713,54345.0593462,54345.060573,54345.0608174,54345.0684744,54345.0706475,54345.0949746,54345.0970694,54345.1269823,54345.1276452,62091.4347303,62091.4465731,62091.4602923,62091.4718737,62091.4744145,62091.4766615,62091.5048956,62091.5057287,62091.5386691,62091.5390609],"5":[608.426546194,2393.54817586,2397.33774326,3739.39537731,5861.90449114,5865.37391263,6681.7434901,6688.23900748,8867.13560737,10674.2509706,10675.9359674,11026.9088913,11034.5125626,12390.7740469,12405.0157698,14784.3423323,16367.1360552,16381.4955351,16435.782071,16437.4956753,17135.4961858,17136.0047738,18393.6735178,18393.8722722,20253.0105595,22477.1436152,22486.8573298,22488.8338638,22502.5420162,22688.2715209,22703.8471778,23076.259184,23095.4305222,23599.8025407,23613.2947905,27043.6437625,27052.4964295,27142.4153385,27156.9399926,27169.2941561,27174.3856686,27188.3874317,27199.5023147,27218.3741906,27235.618612,30191.8455395,30195.0948372,30252.5303095,30257.431284,30284.3549236,30291.0534477,30295.9695178,30297.418648,30316.4113836,30328.7061489,33399.1545266,33400.1409976,33439.8342437,33443.3663633,33471.9702162,33476.9056124,33482.1342349,33489.3372795,33498.4268198,33498.7544824,36658.4963922,36658.7755712,36692.066463,36693.8485143,36713.2020948,36720.1987833,36723.5028894,36735.5247329,36747.7313308,36769.978483],"16":[406.002816979,1531.25693519,1534.79403141,2326.66289549,3526.60333466,3526.89572605,3963.4230461,3965.73508967,5128.7043894,6156.15282438,6161.90159943,6344.10395738,6347.78016228,7129.37007579,7138.38968705,8685.94363129,9943.78355704,9956.44345564,9990.72044754,9993.01282139,10577.0559032,10579.5607169,11745.8751932,11750.6397226,13799.7313072,16923.2172893,16936.4739789,16949.0813519,16952.6614932,17229.8285157,17244.9056889,17803.4734736,17811.6731617,18598.7312912,18612.1966637,25385.9917497,25395.955477,25600.6940601,25608.0233265,25660.1225265,25662.7773393,25684.3977065,25691.8548641,25721.9643258,25735.5869096,33312.078151,33314.9757714,33473.2502233,33473.7654073,33564.3427402,33567.9794814,33575.7562843,33590.6757957,33611.9423406,33622.9732051,42254.8250924,42254.9852519,42393.6415088,42393.8920476,42493.6260894,42495.1276121,42543.6285527,42554.6653267,42555.2246785,42565.8829934,50809.272102,50810.8177774,50944.0987791,50945.7522223,51049.5480611,51056.9615929,51096.474851,51119.8695955,51147.7027994,51166.2226787]}}'

echo "== building Truchas from $SRC (scratch copy with toolchain compatibility shims)"
EXE="$(bash "$SCRATCH/tools/compat_build.sh" "$SRC" "$SCRATCH/w" | tail -1)" || fail "build failed"
[[ -x "$EXE" ]] || fail "build failed: no executable"

CASES="$SCRATCH/cases"; mkdir -p "$CASES"
cp "$SRC/test/em2/em-qcyl-hex.gen" "$SRC/test/em2/em-qcyl-tet.gen" "$CASES/" || fail "em2 mesh files missing"
sed "s/nlk_preconditioner = 'hypre_amg'/nlk_preconditioner = 'ssor'/" "$SRC/test/em2/em2.inp" > "$CASES/base.inp"
grep -q "altmesh_coordinate_scale_factor = 0.01" "$CASES/base.inp" || fail "unexpected em2.inp contents"

export OMPI_MCA_rmaps_base_oversubscribe=1 OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
echo "== running EM partitioning cases"
if python3 "$SCRATCH/tools/driver.py" "$EXE" "$CASES" check; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
