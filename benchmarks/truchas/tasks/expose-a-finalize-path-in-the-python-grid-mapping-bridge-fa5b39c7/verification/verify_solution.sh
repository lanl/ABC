#!/bin/bash
# Hidden verifier: Python grid-mapping finalize + restart-file close.
set -uo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source root inside the workspace.
if [[ -f "$WS/src/python/truchas/TruchasData.py" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/src/python/truchas/TruchasData.py" ]]; then
  SRC="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi

# Private copy of the tree so environment-compat edits never touch the workspace.
COPY="$SCRATCH/src"
mkdir -p "$COPY"
tar -C "$SRC" --exclude=./.git -cf - . | tar -C "$COPY" -xf - || fail "copy of source tree failed"

# --- Compatibility shims for the newer TPL stack baked into the image -------
# (unrelated to the task; the Petaca API in the image dropped parameter_list%name())
grep -rl '%name()' "$COPY/src/truchas" 2>/dev/null | while read -r f; do
  sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g' "$f"
done
f="$COPY/src/truchas/flow/algebraic_turb_model_type.F90"
[[ -f $f ]] && sed -i -E "s/(call params%get\('(cmu|ke fraction)', this%[a-z_]+), (0\.[0-9]+_r8)\)/\1, default=\3)/" "$f"

COMPAT="$SCRATCH/compat"
mkdir -p "$COMPAT/inc"
cp /opt/truchas-tpl/include/exodus*.h "$COMPAT/inc/"
sed -i 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$COMPAT/inc/exodusII.h"
printf 'int interface(void){return 1;}\n' > "$COMPAT/chaco_stub.c"
gcc -shared -fPIC -o "$COMPAT/libchaco.so" "$COMPAT/chaco_stub.c" || fail "stub build failed"

export TRUCHAS_SOURCE_DIR="$COPY"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
BLD="$TRUCHAS_BUILD_DIR"

# Configure (the stock script fails to locate some TPLs; finish with overrides).
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || true
cmake -S "$COPY" -B "$BLD" \
  -D HDF5_hdf5_LIBRARY_RELEASE=/opt/truchas-tpl/lib/libtruchas-hdf5.so \
  -D HDF5_hdf5_hl_LIBRARY_RELEASE=/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so \
  -D EXODUS_INCLUDE_DIR="$COMPAT/inc" \
  -D EXODUS_LIBRARY=/opt/truchas-tpl/lib/libexodus.so \
  -D CHACO_LIBRARY="$COMPAT/libchaco.so" >> "$SCRATCH/configure.log" 2>&1
cmake -S "$COPY" -B "$BLD" >> "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

/opt/truchas-tools/build-truchas.sh --target gridmap fwrite TruchasPython \
    FortranWritePython GridMappingPython > "$SCRATCH/build.log" 2>&1 \
  || { grep -E -A8 "^FAILED|Error" "$SCRATCH/build.log" | head -60; fail "build of python bridge targets failed"; }

PYDIR="$BLD/src/python"
[[ -f "$PYDIR/truchas/TruchasMappedData.py" ]] || fail "TruchasMappedData.py not generated"

H5="$SRC/test/ds11/ds11_golden/ds11.h5"
EXO="$SRC/test/ds11/ds11.g"
[[ -f $H5 && -f $EXO ]] || fail "test data missing"

cat > "$SCRATCH/check.py" <<'EOF'
import sys, os, struct, ctypes, shutil

pydir, h5, exo, work, mode = sys.argv[1:6]
sys.path.insert(0, pydir)
os.chdir(work)
import truchas

def open_paths():
    r = []
    for x in os.listdir("/proc/self/fd"):
        try:
            r.append(os.path.realpath(os.readlink("/proc/self/fd/" + x)))
        except OSError:
            pass
    return r

def parse_records(path):
    """Parse a Fortran sequential unformatted file; return list of payloads."""
    with open(path, "rb") as f:
        data = f.read()
    recs, pos = [], 0
    while pos < len(data):
        if pos + 4 > len(data):
            raise ValueError("truncated record header at %d" % pos)
        (n,) = struct.unpack_from("<i", data, pos)
        if n < 0 or pos + 8 + n > len(data):
            raise ValueError("truncated record at %d" % pos)
        (m,) = struct.unpack_from("<i", data, pos + 4 + n)
        if m != n:
            raise ValueError("record marker mismatch at %d" % pos)
        recs.append(data[pos + 4:pos + 4 + n])
        pos += 8 + n
    return recs

def check_restart(path, expect_ncell):
    real = os.path.realpath(path)
    if real in open_paths():
        print("restart file still open after write_restart returned"); return False
    snap = path + ".snap"
    shutil.copyfile(path, snap)
    try:
        recs = parse_records(snap)
    except ValueError as e:
        print("restart file incomplete when write_restart returned:", e); return False
    if not recs or not recs[0].startswith(b"TRF-3"):
        print("bad magic"); return False
    nfeat = struct.unpack("<i", recs[1])[0]
    k = 2 + nfeat + 1          # skip features + sim spec
    k += 3                     # time, dt, cycle
    ncell = struct.unpack("<i", recs[k])[0]
    if expect_ncell is not None and ncell != expect_ncell:
        print("unexpected ncell", ncell); return False
    # the core temperature record must be present and full length
    sizes = [len(r) for r in recs]
    if sizes.count(8 * ncell) < 3:
        print("core data records missing"); return False
    print("restart ok: %d records, ncell=%d" % (len(recs), ncell))
    return True

if mode == "plain":
    d = truchas.TruchasData(h5)
    out = os.path.join(work, "plain.restart")
    d.write_restart(out, d.num_series())
    sys.exit(0 if check_restart(out, None) else 3)

# mapped mode
d = truchas.TruchasMappedData(h5, exo)
out = os.path.join(work, "mapped.restart")
d.write_restart(out, d.num_series())
if not check_restart(out, 1178):
    sys.exit(3)

if not hasattr(d, "finalize") or not callable(d.finalize):
    print("TruchasMappedData has no finalize()"); sys.exit(4)

logs = [p for p in open_paths() if os.path.basename(p) == "grid-mapper.log"]
if not logs:
    print("expected grid-mapper.log to be open before finalize"); sys.exit(5)

d.finalize()

libs = sorted(set(l.split()[-1] for l in open("/proc/self/maps") if "/libmpi.so" in l))
if not libs:
    print("libmpi not loaded"); sys.exit(6)
mpi = ctypes.CDLL(libs[0])
flag = ctypes.c_int(0)
mpi.MPI_Finalized(ctypes.byref(flag))
if flag.value != 1:
    print("MPI not finalized after finalize()"); sys.exit(7)

if any(os.path.basename(p) == "grid-mapper.log" for p in open_paths()):
    print("grid-mapper.log still open after finalize()"); sys.exit(8)

print("mapped finalize ok")
sys.stdout.flush()
EOF

for mode in plain mapped; do
  W="$SCRATCH/run-$mode"; mkdir -p "$W"
  ( cd "$W" && timeout 600 python3 "$SCRATCH/check.py" "$PYDIR" "$H5" "$EXO" "$W" "$mode" ) > "$W/out.txt" 2>&1
  rc=$?
  grep -v -i "exodus\|probably an error" "$W/out.txt" | tail -20
  [[ $rc -eq 0 ]] || fail "$mode check failed (rc=$rc)"
done

echo PASS
exit 0
