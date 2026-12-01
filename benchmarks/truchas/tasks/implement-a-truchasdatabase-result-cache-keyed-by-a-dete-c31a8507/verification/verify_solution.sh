#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

PYDIR="$SRC/src/python"
[[ -d "$PYDIR/truchas" ]] || fail "missing src/python/truchas"

# --- CMake install list -------------------------------------------------------
python3 - "$PYDIR/CMakeLists.txt" <<'EOF' || fail "PYTHON_SCRIPT_FILES does not list the new modules"
import re, sys
txt = open(sys.argv[1]).read()
txt = re.sub(r"#[^\n]*", "", txt)
m = re.search(r"set\s*\(\s*PYTHON_SCRIPT_FILES\b(.*?)\)", txt, re.S)
if not m: sys.exit(1)
items = set(m.group(1).split())
need = {"truchas/TruchasDatabase.py", "truchas/TruchasStudy.py"}
sys.exit(0 if need <= items else 1)
EOF

# --- Stage an importable copy of the package ----------------------------------
PKG="$SCRATCH/pkg"
mkdir -p "$PKG/fortran_write" "$PKG/grid_mapping"
cp -r "$PYDIR/truchas" "$PKG/truchas"
rm -f "$PKG/truchas/"*.in
cat > "$PKG/truchas/TruchasConfigBuild.py" <<'EOF'
import os
class TruchasConfig:
    mpiexec = "mpiexec"
    exe_dir = "/nonexistent"
    build_dir = "/nonexistent"
    source_dir = "/nonexistent"
    lib_suffix = ".so"
    python_executable = "python3"
    test_build_dir = "/nonexistent/test"
    test_source_dir = "/nonexistent/test"
    truchas_executable = "/nonexistent/truchas"
    write_restart_executable = "/nonexistent/write-restart.py"
    libfwrite = "/nonexistent/libfwrite.so"
    libgridmap = "/nonexistent/libgridmap.so"
EOF
cp "$PKG/truchas/TruchasConfigBuild.py" "$PKG/truchas/TruchasConfigInstall.py"
echo "from .TruchasData import TruchasData" > "$PKG/truchas/TruchasMappedData.py"
: > "$PKG/fortran_write/__init__.py"
: > "$PKG/grid_mapping/__init__.py"

# --- Golden h5 files (distinct cell counts) -----------------------------------
GOLD="$SCRATCH/gold"
mkdir -p "$GOLD"
H5A="$SRC/test/sm-shear/shear_golden/shear.h5"
H5B="$SRC/test/tm-pc/tm-pc_golden/tm-pc.h5"
H5C="$SRC/test/sm-contact/contact-0_golden/contact-0.h5"
for f in "$H5A" "$H5B" "$H5C"; do [[ -f "$f" ]] || fail "missing golden file $f"; done
cp "$H5A" "$GOLD/a.h5"; cp "$H5B" "$GOLD/b.h5"; cp "$H5C" "$GOLD/c.h5"

cat > "$SCRATCH/test_db.py" <<'EOF'
import os, sys, json, hashlib, shutil, subprocess, tempfile
SCR = sys.argv[1]
PKG = os.path.join(SCR, "pkg")
GOLD = os.path.join(SCR, "gold")
sys.path.insert(0, PKG)

import truchas
from truchas import TruchasDatabase, TruchasStudy

errors = []
def check(cond, msg):
    if not cond:
        errors.append(msg)
        print("CHECK FAILED:", msg)
    return cond

def ref_id(p):
    q = dict(p); q.pop("toolpath_file", None)
    return hashlib.sha1(json.dumps(q, sort_keys=True).encode()).hexdigest()

def ncell_of(path):
    import h5py
    with h5py.File(path, "r") as f:
        return f["Simulations/MAIN/Non-series Data/CELLMAP"].size

NA, NB, NC = (ncell_of(os.path.join(GOLD, g)) for g in ("a.h5", "b.h5", "c.h5"))
assert len({NA, NB, NC}) == 3

# ---------------------------------------------------------------- identifier
p1 = {"alpha": 1.5, "beta": 2, "name": "x"}
p1r = {"name": "x", "beta": 2, "alpha": 1.5}
check(TruchasDatabase.identifier(p1) == ref_id(p1), "identifier is SHA1 of sorted JSON")
check(TruchasDatabase.identifier(p1r) == TruchasDatabase.identifier(p1), "identifier key-order invariant")
pt = dict(p1, toolpath_file="abc.json")
pt_copy = dict(pt)
check(TruchasDatabase.identifier(pt) == TruchasDatabase.identifier(p1), "identifier ignores toolpath_file")
check(pt == pt_copy, "identifier does not modify its argument")
check(TruchasDatabase.identifier(dict(p1, alpha=1.6)) != TruchasDatabase.identifier(p1), "identifier changes with values")
other = subprocess.run([sys.executable, "-c",
    "import sys; sys.path.insert(0, sys.argv[1]); from truchas import TruchasDatabase as D; "
    "print(D.identifier({'name':'x','alpha':1.5,'beta':2}))", PKG],
    capture_output=True, text=True)
check(other.stdout.strip() == ref_id(p1), "identifier stable across processes")

# ---------------------------------------------------------------- database
work = tempfile.mkdtemp(dir=SCR)
os.chdir(work)
db = TruchasDatabase(os.path.join("nested", "db"))   # relative, nested
dbdir = os.path.join(work, "nested", "db")
check(os.path.isdir(dbdir), "database directory created")

def make_run(where, stem, gold):
    os.makedirs(where, exist_ok=True)
    inp = os.path.join(where, stem + ".inp")
    with open(inp, "w") as fh: fh.write("deck " + stem + "\n")
    od = os.path.join(where, stem + "_output")
    os.makedirs(od, exist_ok=True)
    shutil.copy(os.path.join(GOLD, gold), os.path.join(od, stem + ".h5"))
    with open(os.path.join(od, "extra.txt"), "w") as fh: fh.write(stem)
    return inp, od

check(not db.exists(p1), "exists false before donate")
check(db.truchas_output(p1) is None, "truchas_output None before donate")

inp, od = make_run("runs", "foo-3", "a.h5")
db.donate(p1, inp, od)                       # relative paths
i1 = ref_id(p1)
check(not os.path.exists(inp) and not os.path.exists(od), "donate moves (not copies) files")
check(os.path.isfile(os.path.join(dbdir, i1 + ".inp")), "input stored as <id>.inp")
dump1 = os.path.join(dbdir, i1 + "_output", "foo-3.h5")
check(os.path.isfile(dump1), "dump stored as <id>_output/<stem>.h5")
check(os.path.isfile(os.path.join(dbdir, i1 + "_output", "extra.txt")), "whole output dir moved")
check(os.path.isfile(os.path.join(dbdir, "database.json")), "database.json written")
check(db.exists(p1) and db.exists(p1r) and db.exists(pt), "exists true after donate")

os.chdir(SCR)
out = db.truchas_output(p1)
check(isinstance(out, truchas.TruchasData), "truchas_output returns TruchasData")
if out is not None:
    check(os.path.samefile(out.filename, dump1), "truchas_output opens stored dump")
    check(out.ncell == NA, "truchas_output reads the right file")

db2 = TruchasDatabase(dbdir)
check(db2.exists(p1), "fresh instance sees entry")
r = subprocess.run([sys.executable, "-c",
    "import sys; sys.path.insert(0, sys.argv[1]); from truchas import TruchasDatabase as D; "
    "d=D(sys.argv[2]); print(d.exists({'alpha':1.5,'beta':2,'name':'x'}), d.truchas_output({'alpha':1.5,'beta':2,'name':'x'}).ncell)",
    PKG, dbdir], capture_output=True, text=True)
check(r.stdout.split() == ["True", str(NA)], "entry persists across processes: %r %r" % (r.stdout, r.stderr[-500:]))

# second entry, then overwrite first
p2 = {"alpha": 3.0, "beta": 4, "name": "y"}
inp, od = make_run(os.path.join(work, "runs2"), "bar", "b.h5")
db.donate(p2, inp, od)                        # absolute paths
check(db.exists(p2) and db.exists(p1), "two entries coexist")
o2 = db.truchas_output(p2)
check(o2 is not None and o2.ncell == NB, "second entry output")

inp, od = make_run(os.path.join(work, "runs3"), "foo-3", "c.h5")
db.donate(dict(p1, toolpath_file="zzz.json"), inp, od)
o1 = db2.truchas_output(p1)
check(o1 is not None and o1.ncell == NC, "re-donate replaces entry")
check(not os.path.exists(os.path.join(dbdir, i1 + "_output", "extra.txt")) or
      open(os.path.join(dbdir, i1 + "_output", "extra.txt")).read() == "foo-3", "re-donate output dir")

# backup
db.backup_database()
bk = os.path.join(dbdir, "database-backup.json")
check(os.path.isfile(bk) and json.load(open(bk)) == json.load(open(os.path.join(dbdir, "database.json"))),
      "backup_database copies database.json")

# delete (run from inside the database directory)
os.chdir(dbdir)
i2 = ref_id(p2)
db.delete(p2)
check(not db.exists(p2), "delete removes entry")
check(not os.path.exists(os.path.join(dbdir, i2 + ".inp")), "delete removes input")
check(not os.path.exists(os.path.join(dbdir, i2 + "_output")), "delete removes output dir")
check(db.exists(p1), "delete leaves other entries")
try:
    db.delete({"never": 1})
except Exception as e:
    check(False, "delete of missing entry raised %r" % e)
check(TruchasDatabase(dbdir).exists(p1) and not TruchasDatabase(dbdir).exists(p2), "delete persisted")
os.chdir(SCR)

# append_new_parameters
db.append_new_parameters({"gamma": 7.0, "alpha": 99.0})
pnew = dict(p1, gamma=7.0)
inew = ref_id(pnew)
check(db.exists(pnew), "append_new_parameters: extended params found")
check(not db.exists(p1), "append_new_parameters: old params gone")
check(not db.exists(dict(p1, gamma=7.0, alpha=99.0)), "append_new_parameters: stored values win")
check(os.path.isfile(os.path.join(dbdir, inew + ".inp")), "append_new_parameters renames input")
check(os.path.isfile(os.path.join(dbdir, inew + "_output", "foo-3.h5")), "append_new_parameters renames output")
on = TruchasDatabase(dbdir).truchas_output(pnew)
check(on is not None and on.ncell == NC, "append_new_parameters: output readable")

# ---------------------------------------------------------------- study
class FakeEnv:
    def __init__(self, input_dir):
        self.input_dir = input_dir
        self.runs = []
        self.gen = []
    def generate_input_deck(self, replacements, template_filename, output_filename):
        self.gen.append(output_filename)
        with open(os.path.join(self.input_dir, template_filename)) as ifh, \
             open(os.path.join(self.input_dir, output_filename), "w") as ofh:
            for line in ifh:
                ofh.write(line.format(**replacements))
    def truchas(self, nprocs, input_file, restart_file=None, output_dir=None):
        self.runs.append((nprocs, input_file))
        name = os.path.splitext(input_file)[0]
        od = os.path.join(self.input_dir, name + "_output")
        os.makedirs(od, exist_ok=True)
        fake_run(os.path.join(self.input_dir, input_file), od, os.path.basename(name) + ".h5")
        return "", truchas.TruchasData(os.path.join(od, os.path.basename(name) + ".h5"))

def fake_run(deck, od, h5name):
    text = open(deck).read()
    x = float([l for l in text.splitlines() if l.startswith("x=")][0][2:])
    gold = ["a.h5", "b.h5", "c.h5"][int(round(x)) % 3]
    shutil.copy(os.path.join(GOLD, gold), os.path.join(od, h5name))
    with open(os.path.join(od, "deck.txt"), "w") as fh: fh.write(text)

def deck_of(output):
    return open(os.path.join(output.directory, "deck.txt")).read()

def metric_x(params, output):
    return "X" + [l for l in deck_of(output).splitlines() if l.startswith("x=")][0][2:]
def metric_n(params, output):
    return "N%d" % output.ncell

swd = tempfile.mkdtemp(dir=SCR)
os.chdir(swd)
with open("template.inp", "w") as fh:
    fh.write("x={x}\ny={y}\nz={z}\ntp={toolpath_file}\n")
with open("template.json", "w") as fh:
    fh.write('{{"x": {x}, "y": {y}}}\n')
env = FakeEnv(swd)
sdb = TruchasDatabase(os.path.join(swd, "sdb"))
st = TruchasStudy(env, sdb, 3)
yfun = lambda p: 2.0 * p["x"]
init = {"x": 0.0, "y": yfun, "z": 0.5}
init_copy = dict(init)
metrics = {"mx": metric_x, "mn": metric_n}

def expected_params(x):
    return {"x": x, "y": 2.0 * x, "z": 0.5}

def read_table(fn):
    lines = [l for l in open(fn).read().splitlines() if l.strip()]
    hdr = lines[0].strip()
    ok = hdr.startswith("#")
    cols = [c.strip() for c in hdr.lstrip("#").split("\t") if c.strip()]
    rows = [[c.strip() for c in l.split("\t") if c.strip()] for l in lines[1:]]
    return ok, cols, rows

def check_table(fn, xs, tag):
    ok, cols, rows = read_table(fn)
    check(ok, tag + ": header starts with #")
    check(cols == ["x", "y", "z", "mx", "mn"], tag + ": header columns %r" % cols)
    check(len(rows) == len(xs), tag + ": row count %d" % len(rows))
    for x, row in zip(xs, rows):
        if not check(len(row) == 5, tag + ": row width %r" % row): continue
        e = expected_params(x)
        try:
            vals = [float(v) for v in row[:3]]
            good = all(abs(a - b) <= 1e-3 * max(abs(b), 1e-30) + 1e-300 for a, b in zip(vals, [e["x"], e["y"], e["z"]]))
        except ValueError:
            good = False
        check(good, tag + ": parameter values %r" % row[:3])
        try:
            check(abs(float(row[3][1:]) - x) < 1e-9 * max(1, abs(x)) and row[3][0] == "X", tag + ": metric mx %r" % row[3])
        except ValueError:
            check(False, tag + ": metric mx %r" % row[3])
        check(row[4] == "N%d" % [NA, NB, NC][int(round(x)) % 3], tag + ": metric mn %r" % row[4])

xs1 = [1.0, 2.0, 3.0]
st.do_1d_parameter_study(init, "x", xs1, metrics, "study.txt")
check(init == init_copy, "do_1d does not modify initial_parameters")
check(len(env.runs) == 3, "do_1d runs each new point once (%d)" % len(env.runs))
check(all(n == 3 for n, _ in env.runs), "nprocs passed to truchas")
for x in xs1:
    e = expected_params(x)
    check(sdb.exists(e), "do_1d donated point x=%g" % x)
    i = ref_id(e)
    check(os.path.isfile(os.path.join(swd, i + ".json")), "toolpath <id>.json generated for x=%g" % x)
    if os.path.isfile(os.path.join(swd, i + ".json")):
        j = json.load(open(os.path.join(swd, i + ".json")))
        check(j == {"x": x, "y": 2.0 * x}, "toolpath contents x=%g" % x)
    o = sdb.truchas_output(e)
    if o is not None:
        d = deck_of(o)
        check("tp=%s.json" % i in d, "deck has toolpath_file=<id>.json")
        check("y=%r" % (2.0 * x) in d, "callable parameter evaluated in deck")
check_table("study.txt", xs1, "study1")

env.runs.clear()
xs2 = [2.0, 4.0, 1.0, 5.0]
st.do_1d_parameter_study(init, "x", xs2, metrics, "study.txt")
check(sorted(os.path.splitext(os.path.basename(f))[0] for _, f in env.runs) is not None and len(env.runs) == 2,
      "do_1d skips cached points (ran %d)" % len(env.runs))
check_table("study.txt", xs2, "study2")

# generate / register workflow
gwd = tempfile.mkdtemp(dir=SCR)
os.chdir(gwd)
shutil.copy(os.path.join(swd, "template.inp"), "template.inp")
shutil.copy(os.path.join(swd, "template.json"), "template.json")
env2 = FakeEnv(gwd)
gdb = TruchasDatabase(os.path.join(gwd, "gdb"))
st2 = TruchasStudy(env2, gdb, 2)
xs3 = [6.0, 7.0, 8.0]
st2.generate_1d_parameter_study_inputs(init, "x", xs3)
check(init == init_copy, "generate does not modify initial_parameters")
check(len(env2.runs) == 0, "generate does not run truchas")
pdir = os.path.join(gwd, "parameter_study_inputs")
ids = [ref_id(expected_params(x)) for x in xs3]
for x, i in zip(xs3, ids):
    deck = os.path.join(pdir, i + ".inp")
    if check(os.path.isfile(deck), "generate wrote <id>.inp for x=%g" % x):
        check("tp=%s.json\n" % i in open(deck).read(), "generated deck toolpath_file=<id>.json")
    tp = os.path.join(pdir, i + ".json")
    if check(os.path.isfile(tp), "generate wrote <id>.json for x=%g" % x):
        check(json.load(open(tp)) == {"x": x, "y": 2.0 * x}, "generated toolpath contents")
# skip existing
marker = os.path.join(pdir, ids[0] + ".inp")
txt0 = open(marker).read()
with open(marker, "a") as fh: fh.write("marker\n")
st2.generate_1d_parameter_study_inputs(init, "x", xs3)
check(open(marker).read() == txt0 + "marker\n", "generate skips existing decks")
with open(marker, "w") as fh: fh.write(txt0)
# "cluster" runs, but skip the last point
for i in ids[:2]:
    od = os.path.join(pdir, i + "_output")
    os.makedirs(od)
    fake_run(os.path.join(pdir, i + ".inp"), od, i + ".h5")
os.remove(os.path.join(pdir, ids[2] + ".inp"))
st2.register_1d_parameter_study_outputs(init, "x", xs3)
check(init == init_copy, "register does not modify initial_parameters")
check(gdb.exists(expected_params(6.0)) and gdb.exists(expected_params(7.0)), "register donated outputs")
check(not gdb.exists(expected_params(8.0)), "register skips missing decks")
o = gdb.truchas_output(expected_params(7.0))
check(o is not None and o.ncell == [NA, NB, NC][7 % 3], "registered output readable")
st2.do_1d_parameter_study(init, "x", xs3[:2], metrics, "g.txt")
check(len(env2.runs) == 0, "do_1d after register runs nothing (%d)" % len(env2.runs))
check_table("g.txt", xs3[:2], "study3")

print("errors:", len(errors))
sys.exit(1 if errors else 0)
EOF

cd "$SCRATCH"
if ! timeout 600 python3 "$SCRATCH/test_db.py" "$SCRATCH"; then
    fail "behavioural test failed"
fi

echo PASS
