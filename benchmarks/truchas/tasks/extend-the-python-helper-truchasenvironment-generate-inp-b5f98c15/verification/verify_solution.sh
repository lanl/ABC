#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

MOD="$SRC/src/python/truchas/TruchasEnvironment.py"
if [ ! -f "$MOD" ]; then
  echo "missing $MOD"
  echo FAIL
  exit 1
fi

cat > "$SCRATCH/check.py" <<'PYEOF'
import sys, os, types, importlib.util, tempfile

mod_path = sys.argv[1]
scratch = sys.argv[2]

pkg = types.ModuleType("truchas")
pkg.__path__ = []
sys.modules["truchas"] = pkg
td = types.ModuleType("truchas.TruchasData")
class TruchasData:
    def __init__(self, *a, **k): pass
td.TruchasData = TruchasData
sys.modules["truchas.TruchasData"] = td
cfg = types.ModuleType("truchas.TruchasConfigBuild")
class TruchasConfig:
    mpiexec = "mpiexec"
    truchas_executable = ""
    write_restart_executable = ""
cfg.TruchasConfig = TruchasConfig
sys.modules["truchas.TruchasConfigBuild"] = cfg
sys.modules["truchas.TruchasConfigInstall"] = cfg

spec = importlib.util.spec_from_file_location("truchas.TruchasEnvironment", mod_path)
m = importlib.util.module_from_spec(spec)
sys.modules["truchas.TruchasEnvironment"] = m
spec.loader.exec_module(m)
TE = m.TruchasEnvironment

failures = []
def check(cond, msg):
    if not cond:
        failures.append(msg)
        print("CHECK FAILED:", msg)

def norm(text):
    lines = [l.rstrip() for l in text.split("\n")]
    while lines and lines[-1] == "":
        lines.pop()
    return lines

def nonblank(text):
    return [l.rstrip() for l in text.split("\n") if l.strip() != ""]

input_dir = os.path.join(scratch, "inputs")
os.makedirs(input_dir)
work_dir = os.path.join(scratch, "work")
exe = os.path.join(scratch, "fake-truchas")
open(exe, "w").close()
wr = os.path.join(scratch, "fake-write-restart")
open(wr, "w").close()

oldcwd = os.getcwd()
os.chdir(scratch)  # templates must be resolved relative to input_dir, not cwd
try:
    tenv = TE("mpiexec", exe, input_dir, wr, working_dir=work_dir)
except Exception as e:
    print("could not construct TruchasEnvironment:", repr(e))
    sys.exit(1)

def write(name, text):
    with open(os.path.join(input_dir, name), "w") as f:
        f.write(text)

def read(name):
    with open(os.path.join(input_dir, name)) as f:
        return f.read()

tA = ("&MESH\n"
      "  mesh_file = 'mesh.gen'\n"
      "  coord_scale_factor = {scale}\n"
      "/\n")
tB = ("&PHYSICS\n"
      "  heat_transport = .true.\n"
      "/\n"
      "\n"
      "&PHYSICAL_CONSTANTS\n"
      "  stefan_boltzmann = {sigma:.3e}  ! {{literal}}\n"
      "/")  # no trailing newline on purpose
tC = ("&OUTPUTS\n"
      "  output_t = 0.0, {tend}\n"
      "  output_dt = {dt}\n"
      "/\n")
write("tA.inp", tA)
write("tB.inp", tB)
write("tC.inp", tC)

repl = {"scale": 0.001, "sigma": 5.67e-8, "tend": 10.0, "dt": 2.5, "unused": 99}
eA = tA.format(**repl)
eB = tB.format(**repl)
eC = tC.format(**repl)

# (1) single string template: old behaviour preserved
try:
    tenv.generate_input_deck(repl, "tA.inp", "single.inp")
    out = read("single.inp")
    check(norm(out) == norm(eA), "single-template output mismatch:\n%r\nexpected\n%r" % (out, eA))
except Exception as e:
    check(False, "single-template call raised %r" % (e,))

# (1b) single template lacking trailing newline
try:
    tenv.generate_input_deck(repl, "tB.inp", "singleB.inp")
    out = read("singleB.inp")
    check(norm(out) == norm(eB), "single-template (B) output mismatch:\n%r" % (out,))
except Exception as e:
    check(False, "single-template (B) call raised %r" % (e,))

# (2) list of two templates; first lacks trailing newline
try:
    tenv.generate_input_deck(repl, ["tB.inp", "tA.inp"], "two.inp")
    out = read("two.inp")
    check(nonblank(out) == nonblank(eB) + nonblank(eA),
          "two-template list output mismatch:\n%r" % (out,))
    lines = [l.rstrip() for l in out.split("\n")]
    check("&MESH" in lines, "second template's first line not on its own line:\n%r" % (out,))
except Exception as e:
    check(False, "two-template list call raised %r" % (e,))

# (3) list of three templates, ordering, repeated template
try:
    tenv.generate_input_deck(repl, ["tC.inp", "tA.inp", "tB.inp", "tC.inp"], "four.inp")
    out = read("four.inp")
    check(nonblank(out) == nonblank(eC) + nonblank(eA) + nonblank(eB) + nonblank(eC),
          "multi-template list output mismatch:\n%r" % (out,))
except Exception as e:
    check(False, "multi-template list call raised %r" % (e,))

# (4) one-element list equals single string
try:
    tenv.generate_input_deck(repl, ["tA.inp"], "one.inp")
    out = read("one.inp")
    check(norm(out) == norm(eA), "one-element list output mismatch:\n%r" % (out,))
except Exception as e:
    check(False, "one-element list call raised %r" % (e,))

# (5) existing output file is overwritten, not appended to
try:
    write("over.inp", "STALE CONTENT THAT MUST VANISH\n")
    tenv.generate_input_deck(repl, ["tA.inp", "tC.inp"], "over.inp")
    out = read("over.inp")
    check("STALE" not in out, "pre-existing output content retained:\n%r" % (out,))
    check(nonblank(out) == nonblank(eA) + nonblank(eC), "overwrite output mismatch:\n%r" % (out,))
    # regenerate with different values: no accumulation
    repl2 = dict(repl, dt=7.0)
    tenv.generate_input_deck(repl2, ["tA.inp", "tC.inp"], "over.inp")
    out = read("over.inp")
    check(nonblank(out) == nonblank(tA.format(**repl2)) + nonblank(tC.format(**repl2)),
          "repeat generation accumulated content:\n%r" % (out,))
except Exception as e:
    check(False, "overwrite test raised %r" % (e,))

# (6) nothing written into cwd
check(not os.path.exists(os.path.join(scratch, "two.inp")), "output written relative to cwd instead of input dir")

os.chdir(oldcwd)
if failures:
    print("%d check(s) failed" % len(failures))
    sys.exit(1)
print("all checks passed")
PYEOF

if python3 "$SCRATCH/check.py" "$MOD" "$SCRATCH"; then
  echo PASS
  exit 0
else
  echo FAIL
  exit 1
fi
