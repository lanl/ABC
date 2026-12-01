#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

PYDIR="$SRC/src/python/truchas"
if [ ! -f "$PYDIR/TruchasStudy.py" ] || [ ! -f "$PYDIR/TruchasDatabase.py" ]; then
  echo "TruchasStudy.py / TruchasDatabase.py not found"
  echo FAIL; exit 1
fi

# Build an isolated copy of the python package with a minimal __init__ so that
# no compiled Truchas components are needed.
mkdir -p "$SCRATCH/pkg/truchas"
for f in "$PYDIR"/*.py; do
  [ "$(basename "$f")" = "__init__.py" ] && continue
  cp "$f" "$SCRATCH/pkg/truchas/"
done
: > "$SCRATCH/pkg/truchas/__init__.py"

cat > "$SCRATCH/check.py" <<'PYEOF'
import os, sys, json, hashlib, tempfile, io, contextlib, traceback

sys.path.insert(0, sys.argv[1])
from truchas.TruchasStudy import TruchasStudy

def ident(d):
    d = {k: v for k, v in d.items() if k != "toolpath_file"}
    return hashlib.sha1(json.dumps(d, sort_keys=True).encode()).hexdigest()

def strip(d):
    return {k: v for k, v in dict(d).items() if k != "toolpath_file"}

class Output:
    def __init__(self, tag): self.tag = tag; self.directory = f"outdir-{tag}"

class TEnv:
    def __init__(self): self.decks = []; self.runs = []
    def generate_input_deck(self, params, template, outfile):
        self.decks.append((dict(params), template, outfile))
    def truchas(self, nprocs, input_file):
        self.runs.append(input_file)
        return "stdout", Output("run-" + os.path.basename(input_file))

class TDB:
    def __init__(self, exists=False):
        self._exists = exists
        self.exists_calls = []; self.donate_calls = []; self.output_calls = []
    def exists(self, params):
        self.exists_calls.append(dict(params)); return self._exists
    def donate(self, params, input_file, output_dir):
        self.donate_calls.append((dict(params), input_file, output_dir))
    def truchas_output(self, params):
        self.output_calls.append(dict(params))
        return Output("db-" + ident(params))

failures = []
def check(cond, msg):
    if not cond: failures.append(msg)

def same_path(a, b):
    return os.path.normpath(os.path.abspath(a)) == os.path.normpath(os.path.abspath(b))

def initial():
    return {"a": 1.0, "b": lambda p: 2.0 * p["a"], "c": 5.0}

def repl(p):
    return {"x": p["a"] + p["b"], "y": 7.0, "name": "case"}

def expected_repl(a):
    r = {"x": a + 2.0 * a, "y": 7.0, "name": "case"}
    return r

points = [1.0, 3.0, 0.5]

def run_case(fn):
    d = tempfile.mkdtemp()
    old = os.getcwd(); os.chdir(d)
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            fn(d)
    except Exception:
        failures.append(f"{fn.__name__} raised:\n" + traceback.format_exc())
    finally:
        os.chdir(old)

# ---------------------------------------------------------------- do_1d, replacement + extra_outputs
def case_do_replacement(d):
    open("template.inp", "w").write("x")
    open("template.json", "w").write("x")
    tenv, tdb = TEnv(), TDB(exists=False)
    st = TruchasStudy(tenv, tdb, 1)
    extra = []; metric_args = []
    def metric(params, out):
        metric_args.append((strip(params), out)); return "%.3e" % (params["a"] * 10)
    def ex(params, out, fname, i):
        with open(fname) as fh: nlines = len([l for l in fh if l.strip()])
        extra.append((strip(params), out, fname, i, nlines))
    st.do_1d_parameter_study(initial(), "a", points, {"m": metric}, "study.txt",
                             replacement_parameters=repl, extra_outputs=ex)
    exp = [expected_repl(a) for a in points]
    ids = [ident(r) for r in exp]
    inp_decks = [x for x in tenv.decks if x[1] == "template.inp"]
    json_decks = [x for x in tenv.decks if x[1] == "template.json"]
    check(len(inp_decks) == 3, f"do: expected 3 template.inp generations, got {len(inp_decks)}")
    check(len(json_decks) == 3, f"do: expected 3 template.json generations, got {len(json_decks)}")
    for k, (r, i_) in enumerate(zip(exp, ids)):
        if k < len(inp_decks):
            params, _, outf = inp_decks[k]
            check(strip(params) == r, f"do: template.inp replacements wrong at {k}: {params} vs {r}")
            check(params.get("toolpath_file") == f"{i_}.json", f"do: toolpath_file wrong at {k}: {params.get('toolpath_file')}")
            check(os.path.basename(outf) == f"{i_}.inp", f"do: input deck name wrong at {k}: {outf}")
            if k < len(tenv.runs):
                check(same_path(tenv.runs[k], outf), f"do: truchas run on {tenv.runs[k]} not {outf}")
        if k < len(json_decks):
            params, _, outf = json_decks[k]
            check(strip(params) == r, f"do: template.json replacements wrong at {k}")
            check(os.path.basename(outf) == f"{i_}.json", f"do: toolpath deck name wrong at {k}: {outf}")
    check([strip(x) for x in tdb.exists_calls] == exp, f"do: exists() args wrong: {tdb.exists_calls}")
    check([strip(x[0]) for x in tdb.donate_calls] == exp, f"do: donate() params wrong: {tdb.donate_calls}")
    for k, x in enumerate(tdb.donate_calls[:3]):
        check(os.path.basename(x[1]) == f"{ids[k]}.inp", f"do: donate input file wrong: {x[1]}")
        check(x[2] == f"outdir-run-{ids[k]}.inp", f"do: donate output dir wrong: {x[2]}")
    check([strip(x) for x in tdb.output_calls] == exp, f"do: truchas_output() args wrong: {tdb.output_calls}")
    # metrics and extra outputs see un-replaced parameters
    pexp = [{"a": a, "b": 2.0 * a, "c": 5.0} for a in points]
    check([m[0] for m in metric_args] == pexp, f"do: metric params wrong: {metric_args}")
    check([m[1].tag for m in metric_args] == ["db-" + i_ for i_ in ids], "do: metric output object wrong")
    check(len(extra) == 3, f"do: extra_outputs called {len(extra)} times, expected 3")
    for k, e in enumerate(extra):
        check(e[0] == pexp[k], f"do: extra_outputs params wrong at {k}: {e[0]}")
        check(getattr(e[1], "tag", None) == "db-" + ids[k], f"do: extra_outputs output wrong at {k}")
        check(e[2] == "study.txt", f"do: extra_outputs filename wrong: {e[2]}")
        check(e[3] == k, f"do: extra_outputs index wrong: {e[3]} vs {k}")
        check(e[4] == k + 2, f"do: extra_outputs called before metrics line written (lines={e[4]}, idx={k})")
    # output table
    lines = [l for l in open("study.txt").read().splitlines() if l.strip()]
    check(len(lines) == 4, f"do: study file has {len(lines)} lines")
    if lines:
        hdr = lines[0].lstrip("#").split()
        check(hdr == ["a", "b", "c", "m"], f"do: header wrong: {hdr}")
    for k, l in enumerate(lines[1:4]):
        vals = [float(v) for v in l.split()]
        check(len(vals) == 4 and abs(vals[0]-points[k]) < 1e-9 and abs(vals[1]-2*points[k]) < 1e-9
              and abs(vals[2]-5.0) < 1e-9 and abs(vals[3]-10*points[k]) < 1e-6,
              f"do: data row wrong at {k}: {l}")

# ---------------------------------------------------------------- do_1d, default (no callbacks), no template.json
def case_do_default(d):
    open("template.inp", "w").write("x")
    tenv, tdb = TEnv(), TDB(exists=False)
    st = TruchasStudy(tenv, tdb, 1)
    st.do_1d_parameter_study(initial(), "a", points, {"m": lambda p, o: "1.0"}, "s2.txt")
    exp = [{"a": a, "b": 2.0 * a, "c": 5.0} for a in points]
    ids = [ident(r) for r in exp]
    check(len(tenv.decks) == 3 and all(x[1] == "template.inp" for x in tenv.decks),
          f"default: unexpected deck generations {[(x[1], x[2]) for x in tenv.decks]}")
    for k, x in enumerate(tenv.decks[:3]):
        check(strip(x[0]) == exp[k], f"default: replacements wrong at {k}: {x[0]}")
        check(x[0].get("toolpath_file") == f"{ids[k]}.json", f"default: toolpath_file wrong at {k}")
        check(os.path.basename(x[2]) == f"{ids[k]}.inp", f"default: input deck name wrong: {x[2]}")
    check([strip(x) for x in tdb.output_calls] == exp, "default: truchas_output args wrong")
    check([strip(x[0]) for x in tdb.donate_calls] == exp, "default: donate args wrong")

# ---------------------------------------------------------------- do_1d, already in database
def case_do_cached(d):
    open("template.inp", "w").write("x")
    tenv, tdb = TEnv(), TDB(exists=True)
    st = TruchasStudy(tenv, tdb, 1)
    got = []
    st.do_1d_parameter_study(initial(), "a", points, {"m": lambda p, o: "1.0"}, "s3.txt",
                             replacement_parameters=repl,
                             extra_outputs=lambda p, o, f, i: got.append((strip(p), o.tag, i)))
    exp = [expected_repl(a) for a in points]
    check(tenv.decks == [] and tenv.runs == [] and tdb.donate_calls == [],
          "cached: should not generate/run/donate when already in database")
    check([strip(x) for x in tdb.output_calls] == exp, "cached: truchas_output args wrong")
    check(got == [({"a": a, "b": 2*a, "c": 5.0}, "db-" + ident(r), k)
                  for k, (a, r) in enumerate(zip(points, exp))], f"cached: extra_outputs wrong: {got}")

# ---------------------------------------------------------------- generate inputs
def case_generate(d):
    open("template.inp", "w").write("x")
    open("template.json", "w").write("x")
    tenv, tdb = TEnv(), TDB()
    st = TruchasStudy(tenv, tdb, 1)
    st.generate_1d_parameter_study_inputs(initial(), "a", points, replacement_parameters=repl)
    exp = [expected_repl(a) for a in points]
    ids = [ident(r) for r in exp]
    check(os.path.isdir("parameter_study_inputs"), "generate: working dir not created")
    inp = [x for x in tenv.decks if x[1] == "template.inp"]
    js = [x for x in tenv.decks if x[1] == "template.json"]
    check(len(inp) == 3 and len(js) == 3, f"generate: wrong number of decks {len(inp)} {len(js)}")
    for k in range(min(3, len(inp))):
        check(strip(inp[k][0]) == exp[k], f"generate: replacements wrong at {k}: {inp[k][0]}")
        check(inp[k][0].get("toolpath_file") == f"{ids[k]}.json", f"generate: toolpath_file wrong at {k}")
        check(same_path(inp[k][2], os.path.join("parameter_study_inputs", f"{ids[k]}.inp")),
              f"generate: input file path wrong: {inp[k][2]}")
    for k in range(min(3, len(js))):
        check(strip(js[k][0]) == exp[k], f"generate: json replacements wrong at {k}")
        check(same_path(js[k][2], os.path.join("parameter_study_inputs", f"{ids[k]}.json")),
              f"generate: toolpath path wrong: {js[k][2]}")
    # default (no replacement) naming
    tenv2 = TEnv()
    st2 = TruchasStudy(tenv2, tdb, 1)
    st2.generate_1d_parameter_study_inputs({"a": 1.0, "b": lambda p: p["a"] + 1}, "a", [4.0])
    e = {"a": 4.0, "b": 5.0}
    inp2 = [x for x in tenv2.decks if x[1] == "template.inp"]
    check(len(inp2) == 1 and strip(inp2[0][0]) == e and
          same_path(inp2[0][2], os.path.join("parameter_study_inputs", f"{ident(e)}.inp")),
          f"generate default: wrong {inp2}")

# ---------------------------------------------------------------- register outputs
def case_register(d):
    exp = [expected_repl(a) for a in points]
    ids = [ident(r) for r in exp]
    os.makedirs("parameter_study_inputs")
    for i_ in ids[:2]:   # only first two exist
        open(os.path.join("parameter_study_inputs", f"{i_}.inp"), "w").write("x")
    tenv, tdb = TEnv(), TDB()
    st = TruchasStudy(tenv, tdb, 1)
    st.register_1d_parameter_study_outputs(initial(), "a", points, replacement_parameters=repl)
    check(len(tdb.donate_calls) == 2, f"register: expected 2 donations, got {len(tdb.donate_calls)}")
    for k, x in enumerate(tdb.donate_calls[:2]):
        check(strip(x[0]) == exp[k], f"register: donate params wrong at {k}: {x[0]}")
        check(same_path(x[1], os.path.join("parameter_study_inputs", f"{ids[k]}.inp")), f"register: input path wrong {x[1]}")
        check(same_path(x[2], os.path.join("parameter_study_inputs", f"{ids[k]}_output")), f"register: output dir wrong {x[2]}")

for c in (case_do_replacement, case_do_default, case_do_cached, case_generate, case_register):
    run_case(c)

if failures:
    for f in failures: print("  -", f)
    sys.exit(1)
print("all checks passed")
PYEOF

if python3 "$SCRATCH/check.py" "$SCRATCH/pkg"; then
  echo PASS
else
  echo FAIL
  exit 1
fi
