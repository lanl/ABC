#!/bin/bash
# Hidden verifier: probe output must report the active flow solver's
# cell-centred velocity (VC) and pressure (P).
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -d "$SRC/src/truchas" && -d "$SRC/truchas/src/truchas" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "no Truchas tree at $SRC"

TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude='.git' --exclude='build' --exclude='install' "$SRC/" "$TREE/" || fail "copy failed"

# Toolchain compatibility adjustments (do not touch probe/diagnostics code).
python3 - "$TREE" <<'PYEOF' || fail "compat patching failed"
import os, re, sys
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)
cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
if not os.path.isfile(cfg):
    open(cfg, 'w').write('''set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "Fortran compile flags")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE TRUE CACHE BOOL "")
set(HDF5_C_COMPILER_EXECUTABLE /usr/bin/false CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(HDF5_C_LIBRARY_hdf5 /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_C_LIBRARY_hdf5_hl /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_HL_LIBRARY_hdf5_hl /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
edit('CMakeLists.txt', lambda s: re.sub(r'(?m)^find_python_package\(scipy[^\n]*\)', '', s))
edit('cmake/Modules/FindExodus.cmake', lambda s: s.replace('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)'))
edit('src/truchas/utilities/integer_set_type.F90', lambda s: s.replace('  elemental subroutine set_add (this, value)', '  subroutine set_add (this, value)'))
edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: s.replace("params%get('cmu', this%cmu, 0.05_r8)", "params%get('cmu', this%cmu, default=0.05_r8)").replace("params%get('ke fraction', this%ke_fraction, 0.1_r8)", "params%get('ke fraction', this%ke_fraction, default=0.1_r8)"))
def mm(s):
    if "any_mesh(smesh))" not in s and "any_mesh(umesh))" not in s:
        return s
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "compat_box%mesh => smesh; call plist%set ('mesh', compat_box)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "compat_box%mesh => umesh; call plist%set ('mesh', compat_box)")
    s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: compat_box\n", 1)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
def stat_fix(s):
    if 'compat_errmsg' in s:
        return s
    t = re.sub(r"(call (?:pp|plist)%get\([^\n]*?), stat=stat\)", r"\1, stat=stat, errmsg=compat_errmsg)", s)
    if t != s:
        t = t.replace("  implicit none\n  private\n", "  implicit none\n  private\n  character(:), allocatable, save :: compat_errmsg\n", 1)
    return t
edit('src/truchas/flow/turbulence_models.F90', stat_fix)
edit('src/truchas/flow/flow_bc_factory_type.F90', stat_fix)
def hy(s):
    if 'compat_hypre_initialized' in s:
        return s
    init = "  static int compat_hypre_initialized = 0;\n  if (!compat_hypre_initialized) { HYPRE_Init(); compat_hypre_initialized = 1; }\n"
    for fn in ('HYPRE_IJMatrixCreate(', 'HYPRE_IJVectorCreate('):
        s = s.replace("{\n  int ierr;\n  ierr = " + fn, "{\n  int ierr;\n" + init + "  ierr = " + fn, 1)
    return s
edit('src/truchas/solver/hypre_ext.c', hy)
PYEOF

export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }

/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build.log" 2>&1 || true
built=0
for i in 1 2 3; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$SCRATCH/build.log" 2>&1; then built=1; break; fi
done
if [[ $built != 1 ]]; then
  grep -E -A8 "FAILED|Error" "$SCRATCH/build.log" | head -60
  fail "build of truchas_exe failed"
fi

EXE=""
for c in "$TRUCHAS_BUILD_DIR"/src/truchas/t-*; do
  [[ -f "$c" && -x "$c" ]] && EXE="$c"
done
[[ -n "$EXE" ]] || fail "truchas executable not found"

MESH="$TREE/test/nat-conv/square-49.g"
RESTART="$TREE/test/nat-conv/restart.bin"
NEWINP="$TREE/test/nat-conv/nat-conv.inp"
OLDINP="$TREE/test/nat-conv-old/nat-conv-old.inp"
for f in "$MESH" "$RESTART" "$NEWINP" "$OLDINP"; do
  [[ -f "$f" ]] || fail "missing test input $f"
done

RUN="$SCRATCH/run"
mkdir -p "$RUN"
cp "$MESH" "$RESTART" "$RUN/"

# Build input decks: short cold-start runs with output every 100 s up to 300 s.
python3 - "$NEWINP" "$OLDINP" "$RUN" <<'PYEOF' || fail "deck generation failed"
import re, sys, os
newinp, oldinp, run = sys.argv[1:4]
def outputs(s, block):
    return re.sub(r'(?is)&OUTPUTS.*?\n/', block, s, count=1)
short = "&OUTPUTS\n  Output_T = 0.0, 300.0\n  Output_Dt = 100.0\n  Short_Output_Dt_Multiplier = 1\n  Output_Dt_Multiplier = 1\n/"
rst = "&OUTPUTS\n  Output_T = 0.0, 60000.0, 60300.0\n  Output_Dt = 60000.0, 100.0\n  Short_Output_Dt_Multiplier = 1, 1\n  Output_Dt_Multiplier = 1, 1\n/"
new = open(newinp).read()
old = open(oldinp).read()
open(os.path.join(run, 'newflow.inp'), 'w').write(outputs(new, short))
open(os.path.join(run, 'newrst.inp'), 'w').write(outputs(new, rst))
open(os.path.join(run, 'legacy.inp'), 'w').write(outputs(old, short))
heat = re.sub(r'(?im)^\s*flow\s*=\s*\.true\.\s*,?\s*$\n', '', outputs(new, short))
open(os.path.join(run, 'heatonly.inp'), 'w').write(heat)
PYEOF

MPI=(mpirun --allow-run-as-root --oversubscribe)
runcase() {
  local np=$1 name=$2; shift 2
  ( cd "$RUN" && timeout 900 "${MPI[@]}" -np "$np" "$EXE" "$@" "$name.inp" > "$name.stdout" 2>&1 )
  local rc=$?
  rm -f "$RUN"/core*
  if [[ $rc != 0 || ! -f "$RUN/${name}_output/${name}.h5" ]]; then
    tail -30 "$RUN/$name.stdout"
    fail "truchas run '$name' failed (rc=$rc)"
  fi
}

runcase 2 newflow
runcase 4 newrst -r:restart.bin
runcase 2 legacy
runcase 1 heatonly

python3 - "$RUN" <<'PYEOF'
import sys, os, re
import numpy as np, h5py
run = sys.argv[1]
ok = True

def load(name):
    f = h5py.File(os.path.join(run, name + '_output', name + '.h5'), 'r')
    return f, f['Simulations/MAIN']

def probe_ds(sim, pname, field):
    for k, v in sim['Probes'].items():
        if re.match(r'P\d+:' + re.escape(field) + r'$', k):
            nm = v.attrs['NAME']
            nm = nm.decode() if isinstance(nm, bytes) else str(nm)
            if nm.strip() == pname:
                return v
    return None

def check_consistency(name, fields, require_motion):
    global ok
    f, sim = load(name)
    cm = sim['Non-series Data/CELLMAP'][:]
    nseries = 0
    maxv = 0.0
    for sid, g in sim['Series Data'].items():
        cyc = int(g.attrs['cycle'])
        nseries += 1
        for pname in ('VhMax', 'VvMax'):
            for fld, ds in fields:
                pv = probe_ds(sim, pname, fld)
                if pv is None:
                    print(f'[{name}] probe {pname} field {fld} missing'); ok = False; continue
                data = pv[:]
                rows = data[np.isclose(data[:, 0], cyc)]
                if rows.shape[0] == 0:
                    print(f'[{name}] probe {pname}:{fld} has no row for cycle {cyc}'); ok = False; continue
                pval = rows[-1, 2:]
                ci = int(pv.attrs['CELL_INDEX'])
                idx = np.where(cm == ci)[0]
                if idx.size != 1:
                    print(f'[{name}] cannot locate probe cell {ci}'); ok = False; continue
                fval = np.atleast_1d(np.asarray(g[ds][idx[0]], dtype=float))
                if pval.shape != fval.shape:
                    print(f'[{name}] {pname}:{fld} shape {pval.shape} vs field {fval.shape}'); ok = False; continue
                scale = max(np.max(np.abs(fval)), 1e-300)
                err = np.max(np.abs(pval - fval))
                if fld == 'VC':
                    maxv = max(maxv, np.max(np.abs(fval)))
                if not (err <= 1e-8 * scale + 1e-30):
                    print(f'[{name}] cycle {cyc} {pname}:{fld} probe={pval} field={fval}'); ok = False
    if nseries < 2:
        print(f'[{name}] too few output series ({nseries})'); ok = False
    if require_motion and not maxv > 1e-7:
        print(f'[{name}] flow field never developed (max |v| = {maxv})'); ok = False
    print(f'[{name}] checked {nseries} series, max |Vc| at probes = {maxv:.3e}')
    f.close()

check_consistency('newflow', [('VC', 'Z_VC'), ('P', 'Z_P')], True)
check_consistency('newrst',  [('VC', 'Z_VC'), ('P', 'Z_P')], True)
check_consistency('legacy',  [('VC', 'Z_VC'), ('P', 'Z_P')], True)

# Heat transfer only (no flow): probes must still be written and sensible.
f, sim = load('heatonly')
cm = sim['Non-series Data/CELLMAP'][:]
for sid, g in sim['Series Data'].items():
    cyc = int(g.attrs['cycle'])
    for pname in ('VhMax', 'VvMax'):
        pv = probe_ds(sim, pname, 'TEMP')
        if pv is None:
            print('[heatonly] TEMP probe missing'); ok = False; continue
        data = pv[:]; rows = data[np.isclose(data[:, 0], cyc)]
        idx = np.where(cm == int(pv.attrs['CELL_INDEX']))[0]
        if rows.shape[0] == 0 or idx.size != 1 or abs(rows[-1, 2] - g['Z_TEMP'][idx[0]]) > 1e-8 * abs(g['Z_TEMP'][idx[0]]):
            print(f'[heatonly] TEMP probe mismatch at cycle {cyc}'); ok = False
        for fld in ('VC', 'P'):
            pv = probe_ds(sim, pname, fld)
            if pv is not None and not np.all(np.isfinite(pv[:])):
                print(f'[heatonly] non-finite {fld} probe values'); ok = False
f.close()

sys.exit(0 if ok else 1)
PYEOF
rc=$?
[[ $rc == 0 ]] || fail "probe/field consistency checks failed"

echo PASS
