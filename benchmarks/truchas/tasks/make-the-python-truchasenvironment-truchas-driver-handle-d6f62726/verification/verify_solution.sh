#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

PYSRC=""
for cand in "$SRC/src/python/truchas" "$SRC/truchas/src/python/truchas"; do
  if [[ -f "$cand/TruchasEnvironment.py" ]]; then PYSRC="$cand"; break; fi
done
[[ -n "$PYSRC" ]] || fail "TruchasEnvironment.py not found under $SRC"

PKGROOT="$SCRATCH/pkg"
mkdir -p "$PKGROOT/truchas" "$SCRATCH/bin"
cp "$PYSRC"/*.py "$PKGROOT/truchas/" 2>/dev/null || true
: > "$PKGROOT/truchas/__init__.py"

cat > "$PKGROOT/truchas/TruchasData.py" <<'EOF'
import os
class TruchasData:
    def __init__(self, filename):
        if not os.path.isfile(filename):
            raise FileNotFoundError("TruchasData: no such file: %s" % filename)
        self.filename = filename
        self.directory = os.path.dirname(filename)
EOF

cat > "$PKGROOT/truchas/TruchasConfigBuild.py" <<EOF
import os
class TruchasConfig:
    mpiexec = "$SCRATCH/bin/mpiexec"
    exe_dir = "$SCRATCH/bin"
    build_dir = "$SCRATCH/nobuild"
    source_dir = "$SCRATCH/nosource"
    lib_suffix = ".so"
    python_executable = "python3"
    test_build_dir = os.path.join(build_dir, "test")
    test_source_dir = os.path.join(source_dir, "test")
    truchas_executable = os.path.join(exe_dir, "truchas")
    write_restart_executable = os.path.join(exe_dir, "write-restart.py")
EOF
cp "$PKGROOT/truchas/TruchasConfigBuild.py" "$PKGROOT/truchas/TruchasConfigInstall.py"

cat > "$SCRATCH/bin/mpiexec" <<'EOF'
#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
out = []
i = 0
while i < len(args):
    a = args[i]
    if a in ("-n", "-np"):
        i += 2
        continue
    out = args[i:]
    break
if not out:
    sys.exit("fake mpiexec: no executable")
os.execv(out[0], out)
EOF

cat > "$SCRATCH/bin/truchas" <<'EOF'
#!/usr/bin/env python3
import os, sys, json
args = sys.argv[1:]
outdir = None
restart = None
inputs = []
for a in args:
    if a.startswith("-o:"):
        outdir = a[3:]
    elif a.startswith("-r:"):
        restart = a[3:]
    elif a.startswith("-"):
        pass
    else:
        inputs.append(a)
if len(inputs) != 1:
    sys.exit("fake truchas: expected exactly one input file, got %r" % inputs)
inp = inputs[0]
if not inp.endswith(".inp") or not os.path.isfile(inp):
    sys.exit("fake truchas: input file %s cannot be read" % inp)
if restart is not None and not os.path.isfile(restart):
    sys.exit("fake truchas: restart file %s does not exist" % restart)
if outdir is None:
    outdir = inp[:-4] + "_output"
os.makedirs(outdir, exist_ok=True)
base = os.path.basename(inp)[:-4]
with open(os.path.join(outdir, base + ".h5"), "w") as f:
    f.write("fake")
log = os.environ.get("FAKE_TRUCHAS_LOG")
if log:
    with open(log, "a") as f:
        f.write(json.dumps({"input": os.path.realpath(inp),
                            "restart": None if restart is None else os.path.realpath(restart),
                            "outdir": os.path.realpath(outdir),
                            "cwd": os.getcwd()}) + "\n")
print("fake truchas done")
EOF
chmod +x "$SCRATCH/bin/mpiexec" "$SCRATCH/bin/truchas"
cp "$SCRATCH/bin/truchas" "$SCRATCH/bin/write-restart.py"

cat > "$SCRATCH/check.py" <<'EOF'
import os, sys, json, shutil, traceback, io, contextlib
scratch = sys.argv[1]
sys.path.insert(0, os.path.join(scratch, "pkg"))
from truchas.TruchasEnvironment import TruchasEnvironment

S = scratch
bindir = os.path.join(S, "bin")
log = os.path.join(S, "truchas.log")
os.environ["FAKE_TRUCHAS_LOG"] = log

def rp(p): return os.path.realpath(p)

def deck(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f: f.write("&MESH /\n")
    return path

failures = []
case_no = [0]

def run_case(name, call, exp_input, exp_h5, exp_restart=None):
    case_no[0] += 1
    root = os.path.join(S, "case%d" % case_no[0])
    if os.path.exists(log): os.remove(log)
    try:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            stdout, output = call(root)
    except BaseException as e:
        failures.append("%s: truchas() raised %s: %s" % (name, type(e).__name__, e))
        return
    with open(log) as f:
        recs = [json.loads(l) for l in f if l.strip()]
    if len(recs) != 1:
        failures.append("%s: expected one truchas invocation, got %d" % (name, len(recs))); return
    rec = recs[0]
    ei = rp(exp_input(root))
    if rec["input"] != ei:
        failures.append("%s: truchas ran input %s, expected %s" % (name, rec["input"], ei))
    eh = rp(exp_h5(root))
    if rp(output.filename) != eh:
        failures.append("%s: returned output file %s, expected %s" % (name, rp(output.filename), eh))
    if not os.path.isfile(eh):
        failures.append("%s: expected h5 output %s was not written" % (name, eh))
    if exp_restart is not None:
        er = rp(exp_restart(root))
        if rec["restart"] != er:
            failures.append("%s: restart passed %s, expected %s" % (name, rec["restart"], er))
    else:
        if rec["restart"] is not None:
            failures.append("%s: unexpected restart %s" % (name, rec["restart"]))
    print("case %-45s %s" % (name, "ok" if not any(x.startswith(name + ":") for x in failures) else "FAILED"))

def env(root):
    ind = os.path.join(root, "inputs")
    wd = os.path.join(root, "work")
    os.makedirs(ind, exist_ok=True)
    cwd = os.path.join(root, "cwd")
    os.makedirs(cwd, exist_ok=True)
    os.chdir(cwd)
    return TruchasEnvironment(os.path.join(bindir, "mpiexec"), os.path.join(bindir, "truchas"),
                              ind, os.path.join(bindir, "write-restart.py"), wd, False), ind, wd

# 1. relative input, default output dir (regression)
def c1(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "deck.inp"))
    return t.truchas(1, "deck.inp")
run_case("relative input, default outdir", c1,
         lambda r: os.path.join(r, "inputs", "deck.inp"),
         lambda r: os.path.join(r, "work", "deck_output", "deck.h5"))

# 2. absolute input elsewhere, default output dir -> in working dir
def c2(root):
    t, ind, wd = env(root); p = deck(os.path.join(root, "elsewhere", "dd", "abscase.inp"))
    return t.truchas(1, os.path.abspath(p))
run_case("absolute input, default outdir", c2,
         lambda r: os.path.join(r, "elsewhere", "dd", "abscase.inp"),
         lambda r: os.path.join(r, "work", "abscase_output", "abscase.h5"))

# 3. relative input with dir components, default output dir
def c3(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "sub", "deeper", "nested.inp"))
    return t.truchas(1, os.path.join("sub", "deeper", "nested.inp"))
run_case("nested relative input, default outdir", c3,
         lambda r: os.path.join(r, "inputs", "sub", "deeper", "nested.inp"),
         lambda r: os.path.join(r, "work", "nested_output", "nested.h5"))

# 4. relative output_dir
def c4(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "deck.inp"))
    return t.truchas(1, "deck.inp", output_dir="myout")
run_case("relative output_dir", c4,
         lambda r: os.path.join(r, "inputs", "deck.inp"),
         lambda r: os.path.join(r, "work", "myout", "deck.h5"))

# 5. absolute output_dir with absolute input
def c5(root):
    t, ind, wd = env(root); p = deck(os.path.join(root, "elsewhere", "absin.inp"))
    return t.truchas(1, os.path.abspath(p), output_dir=os.path.join(root, "absout", "x"))
run_case("absolute output_dir + absolute input", c5,
         lambda r: os.path.join(r, "elsewhere", "absin.inp"),
         lambda r: os.path.join(r, "absout", "x", "absin.h5"))

# 6. absolute output_dir with nested relative input
def c6(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "sub", "nest2.inp"))
    return t.truchas(1, os.path.join("sub", "nest2.inp"), output_dir=os.path.join(root, "absout2"))
run_case("absolute output_dir + nested input", c6,
         lambda r: os.path.join(r, "inputs", "sub", "nest2.inp"),
         lambda r: os.path.join(r, "absout2", "nest2.h5"))

# 7. relative output_dir with nested relative input
def c7(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "sub", "nest3.inp"))
    return t.truchas(1, os.path.join("sub", "nest3.inp"), output_dir=os.path.join("o", "p"))
run_case("relative output_dir + nested input", c7,
         lambda r: os.path.join(r, "inputs", "sub", "nest3.inp"),
         lambda r: os.path.join(r, "work", "o", "p", "nest3.h5"))

# 8. relative restart
def c8(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "deck.inp"))
    os.makedirs(os.path.join(ind, "rs"), exist_ok=True)
    open(os.path.join(ind, "rs", "deck.restart.5"), "w").close()
    return t.truchas(1, "deck.inp", restart_file=os.path.join("rs", "deck.restart.5"))
run_case("relative restart", c8,
         lambda r: os.path.join(r, "inputs", "deck.inp"),
         lambda r: os.path.join(r, "work", "deck_output", "deck.h5"),
         lambda r: os.path.join(r, "inputs", "rs", "deck.restart.5"))

# 9. absolute restart + absolute input + absolute output dir
def c9(root):
    t, ind, wd = env(root); p = deck(os.path.join(root, "far", "rcase.inp"))
    rf = os.path.join(root, "restarts", "rcase.restart.10")
    os.makedirs(os.path.dirname(rf), exist_ok=True); open(rf, "w").close()
    return t.truchas(1, os.path.abspath(p), restart_file=rf, output_dir=os.path.join(root, "ro"))
run_case("absolute restart/input/outdir", c9,
         lambda r: os.path.join(r, "far", "rcase.inp"),
         lambda r: os.path.join(r, "ro", "rcase.h5"),
         lambda r: os.path.join(r, "restarts", "rcase.restart.10"))

# 10. absolute restart with nested relative input, default outdir
def c10(root):
    t, ind, wd = env(root); deck(os.path.join(ind, "a", "b", "rn.inp"))
    rf = os.path.join(root, "restarts2", "rn.restart")
    os.makedirs(os.path.dirname(rf), exist_ok=True); open(rf, "w").close()
    return t.truchas(1, os.path.join("a", "b", "rn.inp"), restart_file=rf)
run_case("absolute restart + nested input", c10,
         lambda r: os.path.join(r, "inputs", "a", "b", "rn.inp"),
         lambda r: os.path.join(r, "work", "rn_output", "rn.h5"),
         lambda r: os.path.join(r, "restarts2", "rn.restart"))

if failures:
    for f in failures: print("  " + f)
    sys.exit(1)
print("all cases ok")
EOF

cd "$SCRATCH"
if python3 "$SCRATCH/check.py" "$SCRATCH"; then
  echo PASS
else
  echo FAIL
  exit 1
fi
