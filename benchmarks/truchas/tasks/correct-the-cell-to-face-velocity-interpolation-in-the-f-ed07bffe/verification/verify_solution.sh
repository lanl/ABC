#!/bin/bash
# Hidden verifier: fluid/void face-velocity fix (free-surf-flow-1/2 exact solution).
set -euo pipefail

SRC_IN="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC_IN/CMakeLists.txt" && -d "$SRC_IN/src/truchas" ]]; then
  SRC="$SRC_IN"
elif [[ -f "$SRC_IN/truchas/CMakeLists.txt" && -d "$SRC_IN/truchas/src/truchas" ]]; then
  SRC="$SRC_IN/truchas"
else
  echo "cannot locate Truchas source under $SRC_IN"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

command -v python3 >/dev/null || fail "python3 missing"
python3 -c 'import h5py, numpy' 2>/dev/null || fail "h5py/numpy missing"

mkdir -p "$SCRATCH/src" "$SCRATCH/fx" "$SCRATCH/runs"
rsync -a --exclude '.git' --exclude 'build' --exclude 'install' "$SRC/" "$SCRATCH/src/" || fail "copy failed"

cat > "$SCRATCH/compat.py" <<'PYEOF'
import re, sys, os
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)

def top(s):
    s = s.replace('find_package(PythonLibs REQUIRED)', '')
    s = s.replace('find_package(NumPy)', '')
    s = re.sub(r'# SWIG program\n.*?(?=\n# -{5,})', '', s, flags=re.S)
    s = re.sub(r'^add_subdirectory\(test\)', '', s, flags=re.M)
    i = s.find('# HDF5 library'); j = s.find('# NetCDF library')
    if i >= 0 and j > i:
        s = s[:i] + '''# HDF5 library
set(HDF5_FOUND True)
set(HDF5_IS_PARALLEL True)
set(HDF5_VERSION 1.14.4)
set(HDF5_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(HDF5_C_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(HDF5_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so)
set(HDF5_C_LIBRARIES ${HDF5_LIBRARIES})
set(HDF5_HL_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so)
add_library(hdf5 INTERFACE)
target_link_libraries(hdf5 INTERFACE ${HDF5_LIBRARIES} MPI::MPI_C)
target_include_directories(hdf5 INTERFACE ${HDF5_INCLUDE_DIRS})

''' + s[j:]
    s = s.replace('find_package(Exodus "514")', '''set(EXODUS_FOUND True)
set(EXODUS_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)
set(EXODUS_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libexodus.so ${NETCDF_C_LIBRARIES})
add_library(exodus UNKNOWN IMPORTED)
set_target_properties(exodus PROPERTIES IMPORTED_LOCATION "${TRUCHAS_TPL_DIR}/lib/libexodus.so"
  INTERFACE_INCLUDE_DIRECTORIES "${EXODUS_INCLUDE_DIRS}" INTERFACE_LINK_LIBRARIES "${NETCDF_C_LIBRARIES}")''')
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\((python|tools)\)', '', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))

def danu_ds(s):
    s = re.sub(r'^(\s*)hid_t(\s+danu_data_read_(int|strings|strings2)\s*\()', r'\1herr_t\2', s, flags=re.M)
    return s
edit('src/packages/danu/src/dataset.c', danu_ds)
edit('src/packages/danu/src/link.c', lambda s: re.sub(r'^hid_t(\s+danu_link_create_)', r'herr_t\1', s, flags=re.M))
edit('src/packages/danu/src/mesh.c', lambda s: re.sub(r'^hid_t(\s+mesh_create_coordinates\s*\()', r'herr_t\1', re.sub(r'^herr_t(\s+mesh_create_connectivity\s*\()', r'hid_t\1', s, flags=re.M), flags=re.M))
edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: re.sub(r"(params%get\('(cmu|ke fraction)',\s*this%\w+,\s*)(0\.)", r"\1default=\3", s))

def mm(s):
    s = re.sub(r"call plist%set \('mesh', any_mesh\((smesh|umesh)\)\)", r"box%mesh => \1; call plist%set ('mesh', box)", s)
    if 'type(any_mesh) :: box' not in s:
        s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: box\n", 1)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
if True:
    open(cfg, 'w').write('''set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "Fortran compile flags")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -Wno-implicit-function-declaration" CACHE STRING "C compile flags")
''')

def pr93762(s):
    if 'compat_errmsg' in s or 'stat=stat)' not in s or '%get' not in s:
        return s
    s2 = re.sub(r"(call \w+%get\([^\n]*?), stat=stat\)", r"\1, stat=stat, errmsg=compat_errmsg)", s)
    if s2 == s:
        return s
    s2 = re.sub(r"^(\s*)integer :: stat\b(.*)$", r"\1integer :: stat\2\n\1character(:), allocatable :: compat_errmsg", s2, flags=re.M)
    return s2
edit('src/truchas/flow/turbulence_models.F90', pr93762)
edit('src/truchas/flow/flow_bc_factory_type.F90', pr93762)

def hyp(s):
    if 'compat_hypre_init' in s:
        return s
    s = s.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\nstatic void compat_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(', '  compat_hypre_init();\n  ierr = HYPRE_IJMatrixCreate(')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(', '  compat_hypre_init();\n  ierr = HYPRE_IJVectorCreate(')
    return s
edit('src/truchas/solver/hypre_ext.c', hyp)
PYEOF

cat > "$SCRATCH/checks.py" <<'PYEOF'
import sys, h5py, numpy as np

def series(fn):
    f = h5py.File(fn, 'r')
    sd = f['Simulations/MAIN/Series Data']
    names = sorted(sd.keys(), key=lambda k: int(k.split()[-1]))
    return [sd[k] for k in names]

def report(name, err, tol):
    ok = bool(np.isfinite(err) and err <= tol)
    print('%s %s: error=%.3e tol=%.1e' % ('ok  ' if ok else 'BAD ', name, err, tol))
    return ok

def fsf(fn, case):
    sgn = 1.0 if case == 1 else -1.0
    S = series(fn)
    ok = len(S) == 3
    if not ok:
        print('BAD  expected 3 output series, got %d' % len(S))
    for g in S:
        t = float(g.attrs['time'])
        vof = g['VOF'][:, 0]; vc = g['Z_VC'][:]; p = g['Z_P'][:]; x = g['CENTROID'][:, 0]
        pos = -2.0 + t if case == 1 else 2.0 - t
        ex = np.where(x < pos-0.1, 1.0, np.where(x > pos+0.1, 0.0, 5*(pos-(x-0.1))))
        tag = 'free-surf-flow-%d t=%.4f' % (case, t)
        ok &= report(tag + ' vof', np.max(np.abs(vof-ex)), 1e-6)
        ok &= report(tag + ' pressure', np.max(np.abs(p)), 1e-8)
        ok &= report(tag + ' x-velocity', np.max(np.where(vof > 0, np.abs(vc[:, 0]-sgn), np.abs(vc[:, 0]))), 1e-9)
        ok &= report(tag + ' y/z-velocity', np.max(np.abs(vc[:, 1:])), 1e-9)
    if abs(float(S[-1].attrs['time']) - 4.0) > 1e-8:
        print('BAD  final time not reached'); ok = False
    return ok

def hs4a(fn):
    ok = True
    for g in series(fn):
        t = float(g.attrs['time']); y = g['CENTROID'][:, 1]; p = g['Z_P'][:]; v = g['Z_VC'][:]
        ok &= report('hydrostatic-4a t=%.2f pressure' % t, np.max(np.abs(p - np.where(y < 0, -2*y, 0.0))), 1e-9)
        ok &= report('hydrostatic-4a t=%.2f |v|' % t, np.max(np.sqrt((v**2).sum(1))), 1e-11)
    return ok

def hs6a(fn):
    ok = True
    for g in series(fn):
        t = float(g.attrs['time']); y = g['CENTROID'][:, 1]; p = g['Z_P'][:]; v = g['Z_VC'][:]
        ex = np.where(y < 0.5, -2*y+1, 0.0)
        ok &= report('hydrostatic-6a t=%.2f pressure' % t, np.linalg.norm(p-ex)/p.size, 1e-2)
        ok &= report('hydrostatic-6a t=%.2f |v|' % t, np.max(np.sqrt((v**2).sum(1))), 1e-11)
    return ok

def ipf1a(fn):
    ok = True
    S = series(fn)
    for g in S[1:]:
        t = float(g.attrs['time']); v = g['Z_VC'][:]
        ok &= report('inviscid-pipe-flow-1a t=%.4f x-velocity' % t, np.max(np.abs(v[:, 0]-2*t)), 1e-10)
        ok &= report('inviscid-pipe-flow-1a t=%.4f y/z-velocity' % t, np.max(np.abs(v[:, 1:])), 1e-11)
    return ok

kind, fn = sys.argv[1], sys.argv[2]
try:
    r = {'fsf1': lambda: fsf(fn, 1), 'fsf2': lambda: fsf(fn, 2),
         'hs4a': lambda: hs4a(fn), 'hs6a': lambda: hs6a(fn), 'ipf1a': lambda: ipf1a(fn)}[kind]()
except Exception as e:
    print('BAD  could not evaluate %s: %s' % (kind, e)); r = False
sys.exit(0 if r else 1)
PYEOF

base64 -d > "$SCRATCH/fx.tgz" <<'B64EOF'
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
3VAL+7xpRezZtbCH3sA8g6h5yor82K8Mj2ee9I7byncux08JwN9CPN6sEbIUY3jh+wfE6fX+PMwF
j57s0FCqpxBnWPl6oc1ntF/dhQ3DZfVx/6WL3yjfWUw+T5zP9C4oSy9BrKw77kJ60++2eQa81yLJ
fMYpYW1bYX5Ntn6VtWfVsJgDPbc3nS909yV7CsXmzsY5qCzORG/8ZeOsLpMlQezU4PRnX1omSy3s
XVqWREmW5wXLMvvRMllaiD04OP344WWy1MIu07K0lGR5frAs8UKZLK3ETgtOP3FHmSy1sI9oWVpL
srwgWJaWCWWytBF7SGX6ts8wv9ZFZbLUwHb0alnaSrK8sFKWF/HPudCFRq9fMu2Dp4/QQ8y7G5zK
H+4v8P7suqD4DoPJYfKYVClXjG3KatvmWiw6wZr4NVi7OQBjFIWfWInf7x7vz5NmOKU+Tb41hNm0
q/gOsY2lWqRTFa0VPlnRSZ6f5SKlsIo2kMa28ruyog1CnRq/kO/UYqehYT5xikpFbJhPuYuUchcp
3zOUTqtOffl3kOcXukhVfm0d43PKq/Ml5P2LdinkPecxHd/7kG+R1ifvWJFOUnKTn5I3Vqe8Ug6l
8qmUV+QcK9Lx5q+ul8HyTqhT3gmh8kr9GW/+1tKnYHmLNEReR9eHItX1vUZ99uVr9fuxGvfh8XV7
U++9lGtw++PTLx+tkd9hVOlpjLTBh6tszyao+5i697V/tcr7qf6kXmu91O2KbldDwv31TdFiu1T5
vIHU3x4Et8v+di2M6vqu9VO3Lzr8Kbb/46W+9qFWe1HZ3o2FtIfSfo+Ou7+vjL9zF+OHy1df/NE6
36+2fFrfg2nM157UFy+cBqcTqxnPqaTS7pCOKToagveNK8LSCwkfDeHnT0+P5x5n+o8zXiUdDcGP
FePVSi84fDSEny+9p9uv2N7yvdR9sV2dx3JS9zt97WHYeEDaw8p733hGU8oxWpSP9acoTyW/GNMd
DRvf1T2eCRuvB8u3U8m3M0Q+3V/sunx1jreKcj1eKVdo+el+a7zy6X5yfPKNKvlGi+UaLN/o0608
tm5neopu3V5feHRf/f7pln+RvJG89cj5nxYe3Uf3z4T7TPasVM6p8hsZHq4OMGmk+qpvp8il+weq
ItZmC4XsYBVAfsPgYKqQ21BdkBq/9bUANZM/ux42tc4mTGCYnFEQG/Ty7bGRYXJmQWzTy9kFsU0v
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
LWa0zgAIAgA=
B64EOF
tar -C "$SCRATCH/fx" -xzf "$SCRATCH/fx.tgz" || fail "fixture extraction failed"

python3 "$SCRATCH/compat.py" "$SCRATCH/src" || fail "compat patching failed"

export TRUCHAS_SOURCE_DIR="$SCRATCH/src"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build0.log" 2>&1 || true
built=0
for attempt in 1 2 3; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build.log" 2>&1; then built=1; break; fi
done
if [[ $built -ne 1 ]]; then
  grep -n -A12 'FAILED\|Error' "$SCRATCH/build.log" | head -80 || true
  fail "build of truchas_exe failed"
fi

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"
echo "executable: $EXE"

MPIRUN_ARGS=(-np 4 --oversubscribe)
if [[ "$(id -u)" == "0" ]]; then
  export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
  MPIRUN_ARGS+=(--allow-run-as-root)
fi

overall=0
run_case() {
  local kind=$1 dir=$2 deck=$3
  shift 3
  local rd="$SCRATCH/runs/$deck"
  mkdir -p "$rd"
  cp "$SCRATCH/fx/$dir/$deck.inp" "$rd/"
  for m in "$@"; do cp "$SCRATCH/fx/$dir/$m" "$rd/"; done
  echo "=== running $deck"
  if ! (cd "$rd" && timeout 900 mpirun "${MPIRUN_ARGS[@]}" "$EXE" "$deck.inp" > run.log 2>&1); then
    grep -v 'HDF5-DIAG\|#00\|major:\|minor:' "$rd/run.log" | tail -25 || true
    echo "BAD  $deck: truchas run failed"
    overall=1
    return
  fi
  local h5="$rd/${deck}_output/${deck}.h5"
  if [[ ! -f "$h5" ]]; then echo "BAD  $deck: no output file"; overall=1; return; fi
  if ! python3 "$SCRATCH/checks.py" "$kind" "$h5"; then overall=1; fi
}

run_case fsf1  fsf free-surf-flow-1 mesh2.g
run_case fsf2  fsf free-surf-flow-2 mesh2.g
run_case hs4a  hs  hydrostatic-4a mesh1.gen
run_case hs6a  hs  hydrostatic-6a mesh2.gen
run_case ipf1a ipf inviscid-pipe-flow-1a mesh1a.gen

if [[ $overall -ne 0 ]]; then
  echo FAIL
  exit 1
fi
echo PASS
