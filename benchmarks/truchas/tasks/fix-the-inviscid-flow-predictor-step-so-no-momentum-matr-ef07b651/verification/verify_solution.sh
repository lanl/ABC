#!/bin/bash
# Hidden verifier: inviscid / explicit-viscous flow predictor fix.
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:-}"
[ -n "$WS" ] || fail "ABC_RUNNER_WORKSPACE not set"
if [ -f "$WS/src/truchas/flow/flow_prediction_type.F90" ]; then SRC="$WS"
elif [ -f "$WS/truchas/src/truchas/flow/flow_prediction_type.F90" ]; then SRC="$WS/truchas"
else fail "cannot locate Truchas source tree under $WS"; fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
echo "verify: source=$SRC scratch=$SCRATCH"

# Private copy of the tree; apply container-compatibility shims (toolchain/TPL
# version drift only -- nothing in the flow solver is touched).
rsync -a --exclude .git "$SRC/" "$SCRATCH/src/" || fail "copy failed"
cat > "$SCRATCH/shim.py" <<'PYEOF'
import os, re, sys, shutil
root = sys.argv[1]
def rd(p):
    with open(os.path.join(root, p), errors='surrogateescape') as f: return f.read()
def wr(p, s):
    with open(os.path.join(root, p), 'w', errors='surrogateescape') as f: f.write(s)
def sub(p, old, new, regex=False):
    fp = os.path.join(root, p)
    if not os.path.isfile(fp): return
    s = rd(p)
    s2 = re.sub(old, new, s, flags=re.M) if regex else s.replace(old, new)
    if s2 != s: wr(p, s2)

base = os.path.join(root, 'config', 'gcc-opt.cmake')
cfg = open(base).read() if os.path.isfile(base) else ''
cfg = cfg.replace('"-fimplicit-none -ffree-line-length-none"', '"-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch"')
cfg += '''
set(PYTHON_EXECUTABLE /usr/bin/python3 CACHE FILEPATH "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR /usr/include/python3.10 CACHE PATH "")
set(NUMPY_INCLUDE_DIRS /usr/include/python3.10/numpy CACHE PATH "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE TRUE CACHE BOOL "")
set(HDF5_C_COMPILER_NO_INTERROGATE TRUE CACHE BOOL "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(HDF5_C_HL_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API" CACHE STRING "")
'''
wr('config/linux-gcc.cmake', cfg)

sub('CMakeLists.txt', 'message(FATAL_ERROR "Could NOT find a suitable swig executable")', 'message(STATUS "SWIG not required")')
sub('CMakeLists.txt', r'^add_subdirectory\(test\)', '#add_subdirectory(test)', True)
sub('src/CMakeLists.txt', r'^add_subdirectory\(tools\)', '#add_subdirectory(tools)', True)
sub('src/CMakeLists.txt', r'^add_subdirectory\(python\)', '#add_subdirectory(python)', True)
sub('src/packages/danu/CMakeLists.txt', r'^set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)', True)
sub('cmake/Modules/FindExodus.cmake', 'find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)')
sub('cmake/Modules/FindExodus.cmake', 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')
sub('src/packages/danu/src/danu_dataset.h', r'^herr_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(', r'hid_t \1(', True)
sub('src/packages/danu/src/danu_link.h', r'^herr_t (danu_link_create_soft|danu_link_create_hard|danu_link_create_external)\(', r'hid_t \1(', True)
sub('src/packages/danu/src/danu_mesh.h', r'^herr_t mesh_create_coordinates\(', 'hid_t mesh_create_coordinates(', True)
sub('src/packages/danu/src/danu_mesh.h', r'^hid_t\s+mesh_create_connectivity\(', 'herr_t mesh_create_connectivity(', True)

mm = 'src/truchas/distributed_mesh/mesh_manager.F90'
if os.path.isfile(os.path.join(root, mm)):
    s = rd(mm)
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "am_%mesh => smesh; call plist%set ('mesh', am_)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "am_%mesh => umesh; call plist%set ('mesh', am_)")
    s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', am_)")
    # declare am_ in each subroutine that uses it
    out = []; lines = s.split('\n'); i = 0
    while i < len(lines):
        out.append(lines[i])
        m = re.match(r'^\s*(recursive\s+)?subroutine\s+\w+', lines[i], re.I)
        if m:
            j = i + 1; body = []
            while j < len(lines) and not re.match(r'^\s*end\s+subroutine', lines[j], re.I):
                body.append(lines[j]); j += 1
            if any('am_' in b for b in body) and not any('type(any_mesh) :: am_' in b for b in body):
                k = 0
                while k < len(body) and not re.match(r'^\s*(integer|logical|real|character|type\s*\(|class\s*\()', body[k], re.I):
                    k += 1
                body.insert(k, '    type(any_mesh) :: am_')
            out.extend(body); i = j; continue
        i += 1
    wr(mm, '\n'.join(out))

hx = 'src/truchas/solver/hypre_ext.c'
if os.path.isfile(os.path.join(root, hx)):
    s = rd(hx)
    if 'abcrunner_hypre_init' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n', '#include "_hypre_parcsr_ls.h"\n\nstatic void abcrunner_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
        s = re.sub(r'(HYPRE_Ext_IJ(?:Matrix|Vector)Create\([^)]*\)\s*\{\n)', r'\1  abcrunner_hypre_init();\n', s)
        wr(hx, s)

get_pos = re.compile(r'(%get\s*\(\s*(?:\'[^\']*\'|"[^"]*")\s*,\s*[\w%]+(?:\([^()]*\))?\s*,(?!\s*(?:default|stat|errmsg)\s*=)\s*)([^,()]+(?:\([^()]*\))?\s*\))')
get_stat = re.compile(r'^(\s*)(call\s+[\w%]+%get\s*\(.*,\s*stat\s*=\s*\w+)\s*\)\s*$')
for d, _, fs in os.walk(os.path.join(root, 'src')):
    for fn in fs:
        if not fn.endswith(('.F90', '.f90')): continue
        p = os.path.join(d, fn)
        with open(p, errors='surrogateescape') as f: s = f.read()
        if '%get' not in s: continue
        lines = s.split('\n'); ch = False
        for n, l in enumerate(lines):
            if l.lstrip().startswith('!'): continue
            l2 = get_pos.sub(r'\1default=\2', l)
            m = get_stat.match(l2)
            if m and 'errmsg' not in l2:
                l2 = m.group(1) + 'block; character(:), allocatable :: abcrunner_em; ' + m.group(2) + ', errmsg=abcrunner_em); end block'
            if l2 != l: lines[n] = l2; ch = True
        if ch:
            with open(p, 'w', errors='surrogateescape') as f: f.write('\n'.join(lines))
PYEOF
python3 "$SCRATCH/shim.py" "$SCRATCH/src" || fail "compat shim failed"

export TRUCHAS_SOURCE_DIR="$SCRATCH/src"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build0.log" 2>&1 \
  || { tail -40 "$SCRATCH/build0.log"; fail "build (pgslib) failed"; }
built=0
for i in 1 2; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe > "$SCRATCH/build$i.log" 2>&1; then built=1; break; fi
done
[ $built = 1 ] || { grep -A15 "FAILED\|Error" "$SCRATCH/build2.log" | head -60; fail "build failed"; }

EXE=""
for c in "$SCRATCH"/build/src/truchas/t-*; do [ -f "$c" ] && [ -x "$c" ] && EXE="$c"; done
[ -n "$EXE" ] || fail "truchas executable not found"

MESHDIR="$SCRATCH/meshes"; mkdir -p "$MESHDIR"
echo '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' | base64 -d | tar xzf - -C "$MESHDIR" || fail "mesh extract failed"

# ---------------------------------------------------------------- decks
common_tail() {
cat <<'EOF'
&FLOW_PREDICTOR
  rel_tol = 1.0e-10
  abs_tol = 0.0
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/
&FLOW_CORRECTOR
  rel_tol = 1.0e-10
  abs_tol = 0.0
  max_ds_iter = 50
  max_amg_iter = 5
  krylov_method = 'cg'
/
&VOLUMETRACKING active = f /
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 3*0.0
  temperature = 0.0
/
&MATERIAL
  material_name    = 'water'
  material_number  = 1
  density          = 1.0
  material_feature = 'background'
/
&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
&PHYSICS
  fluid_flow = .false.
/
&FLOW_DRIVER new_driver = .true. /
EOF
}

# inviscid pipe: mesh, density, inlet pressure
inviscid_deck() {
cat <<EOF
&MESH mesh_file = '$1'/
&OUTPUTS
  output_t = 0.0, 0.05, 1.0
  output_dt = 1.0, 1.0
/
&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt_factor = 1.0
/
&FLOW_OPTIONS
  active = .true.
  inviscid = .true.
  courant_number = 0.3
/
&NUMERICS
  dt_init = 0.03125
  dt_grow = 1.25
  dt_min  = 1.0e-5
  dt_max  = 1.0
/
&FLOW_BC
  face_sets = 1
  condition = 'pressure dirichlet'
  data      = $3
/
&FLOW_BC
  face_sets = 1
  condition = 'velocity neumann'
/
&FLOW_BC
  face_sets = 2
  condition = 'pressure dirichlet'
  data      = 0.0
/
&FLOW_BC
  face_sets = 2
  condition = 'velocity neumann'
/
&FLOW_BC
  face_sets = 3
  condition = 'free slip'
/
&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = $2
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 1.0
  property_name(4) = 'density deviation', property_constant(4) = 0.0
/
EOF
common_tail
}

# viscous 2D channel: density, viscous_implicitness line, viscous_number, end time
viscous_deck() {
cat <<EOF
&MESH mesh_file = 'mesh2a.gen'/
&OUTPUTS
  output_t = 0.0, $4
  output_dt = 1.0
/
&SIMULATION_CONTROL
  phase_start_times = $4
  phase_init_dt_factor = 1.0
/
&FLOW_OPTIONS
  active = .true.
  inviscid = .false.
  courant_number = 0.5
  viscous_number = $3
  $2
/
&NUMERICS
  dt_init = 0.001
  dt_grow = 1.1
  dt_min  = 1.0e-5
  dt_max  = 1.0
/
&FLOW_BC
  face_sets = 1
  condition = 'pressure dirichlet'
  data      = 3.0
/
&FLOW_BC
  face_sets = 1
  condition = 'velocity neumann'
/
&FLOW_BC
  face_sets = 2
  condition = 'pressure dirichlet'
  data      = 0.0
/
&FLOW_BC
  face_sets = 2
  condition = 'velocity neumann'
/
&FLOW_BC
  face_sets = 3
  condition = 'no slip'
/
&FLOW_BC
  face_sets = 4
  condition = 'free slip'
/
&PHASE
  name = 'water'
  property_name(1) = 'density',       property_constant(1) = $1
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'viscosity',     property_constant(3) = 3.0
  property_name(4) = 'density deviation', property_constant(4) = 0.0
/
EOF
common_tail
}

run_case() { # name
  local d="$SCRATCH/run_$1"
  ( cd "$d" && timeout 900 mpirun --allow-run-as-root --oversubscribe -np 4 "$EXE" case.inp > run.log 2>&1 )
  local rc=$?
  echo "verify: case $1 exit status $rc"
  return $rc
}

mkcase() { mkdir -p "$SCRATCH/run_$1"; cp "$MESHDIR"/*.gen "$SCRATCH/run_$1/"; }

mkcase inv_a; inviscid_deck mesh1a.gen 3.0 6.0 > "$SCRATCH/run_inv_a/case.inp"
mkcase inv_b; inviscid_deck mesh1a-rotx.gen 1.5 6.0 > "$SCRATCH/run_inv_b/case.inp"
mkcase inv_c; inviscid_deck mesh1a.gen 0.5 2.0 > "$SCRATCH/run_inv_c/case.inp"
mkcase visc_impl; viscous_deck 1.0 "" 0.5 1.5 > "$SCRATCH/run_visc_impl/case.inp"
mkcase visc_expl; viscous_deck 3.0 "viscous_implicitness = 0.0" 0.1 6.0 > "$SCRATCH/run_visc_expl/case.inp"

ok=1
for c in inv_a inv_b inv_c visc_impl visc_expl; do run_case $c || ok=0; done

cat > "$SCRATCH/check.py" <<'PYEOF'
import sys, glob, h5py, numpy as np
scr = sys.argv[1]
bad = []
def series(case):
    fs = glob.glob(scr + '/run_%s/*_output/*.h5' % case)
    if not fs:
        bad.append('%s: no output file' % case); return None
    try:
        f = h5py.File(fs[0], 'r')
        sd = f['Simulations/MAIN/Series Data']
        out = []
        for k in sorted(sd, key=lambda x: int(x.split()[-1])):
            g = sd[k]
            out.append((float(g.attrs['time']), g['Z_VC'][:], g['CENTROID'][:]))
        return out
    except Exception as e:
        bad.append('%s: cannot read output (%s)' % (case, e)); return None

def inviscid(case, accel):
    s = series(case)
    if s is None: return
    if len(s) < 3 or abs(s[-1][0] - 1.0) > 1e-12:
        bad.append('%s: run did not reach t=1 (series=%d)' % (case, len(s))); return
    for t, v, _ in s[1:]:
        if not np.all(np.isfinite(v)):
            bad.append('%s t=%g: non-finite velocity' % (case, t)); continue
        U = accel * t
        ex = np.max(np.abs(v[:, 0] - U)) / U
        et = np.max(np.abs(v[:, 1:])) / U
        print('  %s t=%.6g expected U=%.6g  rel err axial=%.3e transverse=%.3e' % (case, t, U, ex, et))
        if ex > 1e-9 or et > 1e-9:
            bad.append('%s t=%g: velocity not U=%g*t (rel err %.3e / %.3e)' % (case, t, accel, ex, et))

def viscous(case, tend, tol):
    s = series(case)
    if s is None: return
    t, v, c = s[-1]
    if abs(t - tend) > 1e-9:
        bad.append('%s: run did not reach t=%g (last t=%g)' % (case, tend, t)); return
    if not np.all(np.isfinite(v)):
        bad.append('%s: non-finite velocity' % case); return
    u = (1 - c[:, 1]**2) / 2
    ex = np.max(np.abs(v[:, 0] - u)); et = np.max(np.abs(v[:, 1:]))
    print('  %s t=%g  max |u-u_exact|=%.3e  max transverse=%.3e' % (case, t, ex, et))
    if ex > tol or et > 1e-8:
        bad.append('%s: steady profile wrong (err %.3e, transverse %.3e)' % (case, ex, et))

inviscid('inv_a', 2.0)    # (6-0)/(3.0*1)
inviscid('inv_b', 4.0)    # (6-0)/(1.5*1), rotated mesh
inviscid('inv_c', 4.0)    # (2-0)/(0.5*1)
viscous('visc_impl', 1.5, 2.0e-3)
viscous('visc_expl', 6.0, 2.0e-3)
for b in bad: print('verify: ' + b)
sys.exit(1 if bad else 0)
PYEOF
python3 "$SCRATCH/check.py" "$SCRATCH" || ok=0

if [ $ok != 1 ]; then
  for c in inv_a visc_expl; do echo "--- tail of $c log"; tail -5 "$SCRATCH/run_$c/run.log" 2>/dev/null; done
  echo FAIL; exit 1
fi
echo PASS
exit 0
