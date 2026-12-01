#!/bin/bash
# Hidden verifier: Truchas HDF5 output file must be closed between writes.
set -euo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

# The tree may be the repo root or contain a truchas/ subdirectory.
if [[ -f $SRC/CMakeLists.txt && -d $SRC/src/truchas ]]; then
  TSRC=$SRC
elif [[ -f $SRC/truchas/CMakeLists.txt && -d $SRC/truchas/src/truchas ]]; then
  TSRC=$SRC/truchas
else
  fail "no Truchas source tree found under $SRC"
fi

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

# The TPL prefix is normally made compatible with this source tree by the
# environment setup step.  If that has not happened, build a private
# compatible prefix in scratch space (the system prefix is left untouched).
mkfarm() {
  # mkfarm ORIG DEST : build a Truchas-compatible TPL prefix in DEST from the TPL install ORIG
  local ORIG=$1 D=$2
  local CHACO=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  local PETTAR; PETTAR=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz | head -1)
  rm -rf "$D"; mkdir -p "$D"/include "$D"/lib "$D"/cmake "$D"/.work
  local f d
  for d in bin share; do ln -sfn "$ORIG/$d" "$D/$d"; done
  for f in "$ORIG"/include/*; do ln -sf "$f" "$D"/include/; done
  for f in "$ORIG"/lib/* "$ORIG"/lib/.[!.]*; do [ -e "$f" ] && ln -sf "$f" "$D"/lib/; done
  for f in "$ORIG"/cmake/*; do ln -sf "$f" "$D"/cmake/; done
  # HDF5: accept 1.14 for a 1.10 request
  rm -f "$D"/cmake/hdf5-config.cmake "$D"/cmake/hdf5-config-version.cmake
  echo "include(\"$ORIG/cmake/hdf5-config.cmake\")" > "$D"/cmake/hdf5-config.cmake
  printf 'set(PACKAGE_VERSION "1.14.4")\nset(PACKAGE_VERSION_COMPATIBLE TRUE)\n' > "$D"/cmake/hdf5-config-version.cmake
  # Exodus: numeric API version and legacy library name
  rm -f "$D"/include/exodusII.h
  { echo "#include \"$ORIG/include/exodusII.h\""; echo '#undef EX_API_VERS_NODOT'; echo '#define EX_API_VERS_NODOT 825'; } > "$D"/include/exodusII.h
  ln -sf "$ORIG"/lib/libexodus.so "$D"/lib/libexoIIv2c.so
  # Chaco: short assignment array interface, caller-owned graph arrays
  local W="$D"/.work/chaco; cp -r "$CHACO" "$W"
  sed -i 's/^int    FREE_GRAPH                = TRUE;/int    FREE_GRAPH                = FALSE;/' "$W"/main/user_params.c
  sed -i 's/^#define INTER_FACE interface$/#define INTER_FACE chaco_interface_int/' "$W"/main/chaco.h
  cat > "$W"/main/short_wrap.c <<'EOC'
#include <stdlib.h>
#include "chaco.h"
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts,
              float *x, float *y, float *z, char *outassignname, char *outfilename,
              short *assignment, int architecture, int ndims_tot, int mesh_dims[3],
              double *goal, int global_method, int local_method, int rqi_flag,
              int vmax, int ndims, double eigtol, long seed)
{
  int i, ierr;
  int *a = (int *) malloc((nvtxs > 0 ? nvtxs : 1) * sizeof(int));
  ierr = chaco_interface_int(nvtxs, start, adjacency, vwgts, ewgts, x, y, z,
      outassignname, outfilename, a, architecture, ndims_tot, mesh_dims, goal,
      global_method, local_method, rqi_flag, vmax, ndims, eigtol, seed);
  for (i = 0; i < nvtxs; i++) assignment[i] = (short) a[i];
  free(a);
  return ierr;
}
EOC
  mkdir -p "$D"/.work/chacoobj
  ( cd "$D"/.work/chacoobj && gcc -O2 -fPIC -w -I"$W"/main -I"$W"/util -c $(find "$W" -name '*.c' ! -name main.c) && ar rcs "$D"/lib/libchaco.a ./*.o )
  # Petaca: legacy API aliases, no GNU_PR93762 workaround, HYPRE_Initialize at load
  mkdir -p "$D"/.work/pet
  tar xzf "$PETTAR" -C "$D"/.work/pet
  local P; P=$(ls -d "$D"/.work/pet/petaca-*)
  sed -i 's/^\(  \$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>\)/#\1/' "$P"/CMakeLists.txt
  python3 - "$P"/src/parameter_list_type.F90 <<'EOP'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("    procedure :: set_path\n", "    procedure :: set_path\n    procedure :: name => path\n    procedure :: set_name => set_path\n", 1)
s = s.replace("        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64\n    procedure, private ::",
              "        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64, get_scalar_real64_legacy\n    procedure, private :: get_scalar_real64_legacy\n    procedure, private ::", 1)
leg = '''
  subroutine get_scalar_real64_legacy(this, name, value, dflt)
    class(parameter_list), intent(inout) :: this
    character(*), intent(in) :: name
    real(real64), intent(out) :: value
    real(real64), intent(in) :: dflt
    call this%get(name, value, default=dflt)
  end subroutine get_scalar_real64_legacy

  recursive subroutine get_scalar_real64('''
s = s.replace("\n  recursive subroutine get_scalar_real64(", leg, 1)
open(p, 'w').write(s)
EOP
  printf '#include "HYPRE_utilities.h"\n__attribute__((constructor)) static void petaca_compat_hypre_init(void){ if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n' > "$P"/src/hypre_init_compat.c
  sed -i 's/^    timer_tree_type.F90$/    timer_tree_type.F90\n    hypre_init_compat.c/' "$P"/src/CMakeLists.txt
  sed -i "s|^target_link_libraries(petaca PUBLIC YAJL::YAJL dl)|target_link_libraries(petaca PUBLIC YAJL::YAJL dl $ORIG/lib/libHYPRE.so MPI::MPI_C)\ntarget_include_directories(petaca PRIVATE $ORIG/include)\nfind_package(MPI REQUIRED COMPONENTS C)|" "$P"/src/CMakeLists.txt
  cmake -S "$P" -B "$D"/.work/petb -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 \
      -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_PREFIX_PATH="$ORIG" -DCMAKE_BUILD_RPATH="$ORIG/lib" >/dev/null
  cmake --build "$D"/.work/petb --target petaca >/dev/null
  rm -f "$D"/lib/libpetaca.so "$D"/lib/*.mod
  cp "$D"/.work/petb/src/libpetaca.so "$D"/lib/
  cp "$D"/.work/petb/src/mod_files/*.mod "$D"/lib/
  touch "$D"/.truchas-compat-farm
}

if [[ ! -f $TRUCHAS_TPL_DIR/.truchas-compat-applied ]]; then
  echo "== building private TPL compatibility prefix"
  mkfarm "$TRUCHAS_TPL_DIR" "$SCRATCH/tpl" > "$SCRATCH/tplfarm.log" 2>&1 || { tail -20 "$SCRATCH/tplfarm.log"; fail "TPL compat prefix"; }
  export TRUCHAS_TPL_DIR="$SCRATCH/tpl"
fi

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -E "Error|error:" -A3 "$SCRATCH/build.log" | head -60; fail "build failed"; }

EXE=$(ls "$TRUCHAS_BUILD_DIR"/src/truchas/t-* 2>/dev/null | head -1)
[[ -x $EXE ]] || fail "truchas executable not found"

# ---------------------------------------------------------------------------
# Probe library: a user function (FUNCTION type='library') used as a boundary
# flux.  It is evaluated during the time stepping; at given simulation times it
# records whether this process holds the output .h5 file open and (once) runs an
# external reader on the file.  It can also trigger the abnormal-termination
# path (TLS_fatal) at a given time.
# ---------------------------------------------------------------------------
P="$SCRATCH/probe"; mkdir -p "$P"
cat > "$P/hook.c" <<'EOF'
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <limits.h>
#include <dlfcn.h>
static int done[64];
static int h5_is_open(const char *h5)
{
  char want[PATH_MAX];
  if (!realpath(h5, want)) return 0;
  DIR *d = opendir("/proc/self/fd");
  if (!d) return -1;
  struct dirent *e; int found = 0;
  while ((e = readdir(d))) {
    char p[PATH_MAX], tgt[PATH_MAX];
    snprintf(p, sizeof(p), "/proc/self/fd/%s", e->d_name);
    ssize_t n = readlink(p, tgt, sizeof(tgt)-1);
    if (n > 0) { tgt[n] = 0; if (strcmp(tgt, want) == 0) found = 1; }
  }
  closedir(d);
  return found;
}
double probe_hook(const double *x, const double *p)
{
  const char *thr = getenv("VPROBE_TIMES");
  const char *cmd = getenv("VPROBE_CMD");
  const char *h5  = getenv("VPROBE_H5");
  const char *fdl = getenv("VPROBE_FDLOG");
  const char *rk  = getenv("OMPI_COMM_WORLD_RANK");
  int rank = rk ? atoi(rk) : 0;
  if (thr && cmd && h5 && fdl) {
    char buf[1024]; strncpy(buf, thr, sizeof(buf)-1); buf[sizeof(buf)-1] = 0;
    int k = 0; char *tok = strtok(buf, ",");
    while (tok && k < 64) {
      double t = atof(tok);
      if (!done[k] && x[0] > t) {
        done[k] = 1;
        char fn[PATH_MAX]; snprintf(fn, sizeof(fn), "%s.%d", fdl, rank);
        FILE *f = fopen(fn, "a");
        if (f) { fprintf(f, "%d %.17g %d\n", k, x[0], h5_is_open(h5)); fclose(f); }
        char mk[PATH_MAX]; snprintf(mk, sizeof(mk), "%s.mark%d", fdl, k);
        FILE *m = fopen(mk, "wx");
        if (m) {
          fclose(m);
          char c[4096];
          snprintf(c, sizeof(c), "%s %d %.17g", cmd, k, x[0]);
          if (system(c) != 0) { }
        }
      }
      tok = strtok(NULL, ","); k++;
    }
  }
  {
    const char *ft = getenv("VPROBE_FATAL_T");
    if (ft && x[0] > atof(ft)) {
      void (*fatal)(const char *, size_t) = (void (*)(const char *, size_t))
          dlsym(RTLD_DEFAULT, "__truchas_logging_services_MOD_tls_fatal");
      const char *nf = getenv("VPROBE_NOFATAL");
      if (fatal) {
        static const char msg[] = "verification probe requested abort";
        fatal(msg, sizeof(msg)-1);
      } else if (nf) {
        FILE *f = fopen(nf, "w"); if (f) fclose(f);
        exit(0);
      }
      abort();
    }
  }
  return 0.0;
}
EOF
gcc -shared -fPIC -O2 "$P/hook.c" -o "$P/libprobe.so" -ldl || fail "could not build probe library"

cat > "$P/snap.py" <<'EOF'
import sys, os, json, hashlib
import numpy as np
def h(a):
    a = np.ascontiguousarray(np.asarray(a))
    return hashlib.sha1(a.tobytes()).hexdigest() + str(a.shape)
def dump(path):
    import h5py
    res = {}
    with h5py.File(path, "r") as f:
        res["meshes"] = {}
        if "Meshes" in f:
            for m in f["Meshes"]:
                g = f["Meshes"][m]
                res["meshes"][m] = {k: h(g[k][()]) for k in g if isinstance(g[k], h5py.Dataset)}
        sims = {}
        for s in (f["Simulations"] if "Simulations" in f else []):
            g = f["Simulations"][s]
            d = {"attrs": {k: float(np.asarray(v).ravel()[0]) for k, v in g.attrs.items()
                           if np.asarray(v).dtype.kind in "if" and np.asarray(v).size == 1}}
            d["nonseries"] = {k: h(g["Non-series Data"][k][()]) for k in g["Non-series Data"]} if "Non-series Data" in g else None
            d["has_series_group"] = "Series Data" in g
            ser = {}
            if "Series Data" in g:
                for n in g["Series Data"]:
                    sg = g["Series Data"][n]
                    ser[n] = {"cycle": int(np.asarray(sg.attrs["cycle"]).ravel()[0]),
                              "seq": int(np.asarray(sg.attrs["sequence number"]).ravel()[0]),
                              "time": float(np.asarray(sg.attrs["time"]).ravel()[0]),
                              "data": {k: h(sg[k][()]) for k in sg if isinstance(sg[k], h5py.Dataset)}}
            d["series"] = ser
            sims[s] = d
        res["sims"] = sims
    return res
if __name__ == "__main__":
    if sys.argv[1] == "final":
        out = {"ok": True}
        try:
            out.update(dump(sys.argv[2]))
        except Exception as e:
            out = {"ok": False, "err": repr(e)}
        json.dump(out, open(sys.argv[3], "w"))
    else:
        k, t = int(sys.argv[1]), float(sys.argv[2])
        res = {"k": k, "t": t}
        try:
            res.update(dump(os.environ["VPROBE_H5"])); res["ok"] = True
        except Exception as e:
            res["ok"] = False; res["err"] = repr(e)
        with open(os.environ["VPROBE_OUT"], "a") as o:
            o.write(json.dumps(res) + "\n")
EOF

cat > "$P/check.py" <<'EOF'
import sys, json, glob, os
mode, rundir, nranks, nthr = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
errs = []
def E(m): errs.append(m)
fdfiles = sorted(glob.glob(os.path.join(rundir, "fd.[0-9]*")))
if len(fdfiles) != nranks:
    E("expected fd records from %d ranks, got %d" % (nranks, len(fdfiles)))
for fn in fdfiles:
    lines = [l.split() for l in open(fn) if l.strip()]
    if len(lines) != nthr:
        E("%s: expected %d probe records, got %d" % (os.path.basename(fn), nthr, len(lines)))
    for k, t, op in lines:
        if op != "0":
            E("rank file %s: output .h5 file is held open by a Truchas process at t=%s (between output writes)" % (os.path.basename(fn), t))
snaps = []
sp = os.path.join(rundir, "probe.jsonl")
if os.path.exists(sp):
    snaps = [json.loads(l) for l in open(sp) if l.strip()]
if len(snaps) != nthr:
    E("expected %d mid-run snapshots, got %d" % (nthr, len(snaps)))
final = json.load(open(os.path.join(rundir, "final.json")))
if not final.get("ok"):
    E("final output file not readable: %s" % final.get("err"))
    print("\n".join(errs)); sys.exit(1)

def check_layout(d, label):
    if "DEFAULT" not in d["meshes"]:
        E("%s: /Meshes/DEFAULT missing" % label); return
    m = d["meshes"]["DEFAULT"]
    for ds in ("Nodal Coordinates", "Element Connectivity"):
        if ds not in m: E("%s: mesh dataset %r missing" % (label, ds))
    if "MAIN" not in d["sims"]:
        E("%s: /Simulations/MAIN missing" % label); return
    main = d["sims"]["MAIN"]
    ns = main["nonseries"] or {}
    for ds in ("CELLMAP", "BLOCKID", "CELLPART", "NODEMAP", "NODEPART", "NUMPROCS"):
        if ds not in ns: E("%s: MAIN Non-series Data %r missing" % (label, ds))
    ser = main["series"]
    n = len(ser)
    names = sorted(ser, key=lambda s: ser[s]["seq"])
    if sorted(names) != sorted("Series %d" % i for i in range(1, n + 1)):
        E("%s: series groups not consecutively numbered: %s" % (label, sorted(ser)))
    seqs = [ser[s]["seq"] for s in names]
    if seqs != list(range(1, n + 1)):
        E("%s: sequence numbers %s" % (label, seqs))
    for s in names:
        if "Series %d" % ser[s]["seq"] != s:
            E("%s: %s has sequence number %d" % (label, s, ser[s]["seq"]))
        if not ser[s]["data"]:
            E("%s: %s has no datasets" % (label, s))
    times = [ser[s]["time"] for s in names]; cycs = [ser[s]["cycle"] for s in names]
    if times != sorted(times) or len(set(times)) != len(times): E("%s: series times not increasing %s" % (label, times))
    if cycs != sorted(cycs): E("%s: series cycles not increasing %s" % (label, cycs))
    return n

nfinal = check_layout(final, "final file")
prev = 0
for s in snaps:
    lab = "snapshot at t=%g" % s["t"]
    if not s.get("ok"):
        E("%s: external reader could not open the output file while the simulation was running: %s" % (lab, s.get("err"))); continue
    n = check_layout(s, lab)
    if n is None: continue
    if n < s["k"] + 2: E("%s: only %d series present" % (lab, n))
    if n < prev: E("%s: series count decreased" % lab)
    prev = n
    # everything visible mid-run must be preserved unchanged in the final file
    if s["meshes"] != final["meshes"]: E("%s: mesh data differs from final file" % lab)
    for sim, d in s["sims"].items():
        if sim not in final["sims"]:
            E("%s: simulation group %s missing from final file" % (lab, sim)); continue
        fd = final["sims"][sim]
        for k, v in (d["nonseries"] or {}).items():
            if (fd["nonseries"] or {}).get(k) != v:
                E("%s: %s Non-series Data %s changed/missing in final file" % (lab, sim, k))
        for k, v in d["series"].items():
            if fd["series"].get(k) != v:
                E("%s: %s %s changed/missing in final file" % (lab, sim, k))
        for k, v in d["attrs"].items():
            if fd["attrs"].get(k) != v:
                E("%s: %s attribute %s changed in final file" % (lab, sim, k))

if mode == "heat":
    if nfinal is not None and nfinal != 5:
        E("final file: expected 5 output series (t = 0, 0.25, 0.5, 0.75, 1.0), got %d" % nfinal)
if mode == "em":
    em = sorted(k for k in final["sims"] if k.startswith("EM"))
    if len(em) < 2:
        E("final file: expected several EM simulation groups, got %s" % em)
    for k in em:
        ns = final["sims"][k]["nonseries"] or {}
        if "JOULE" not in ns: E("final file: %s lacks JOULE" % k)
    if em != ["EM%03d" % i for i in range(1, len(em) + 1)]:
        E("final file: EM groups not consecutively numbered: %s" % em)
    seen = [sorted(k for k in s.get("sims", {}) if k.startswith("EM")) for s in snaps if s.get("ok")]
    if not seen or not seen[0]:
        E("EM groups not visible in mid-run snapshots")
    if seen and len(seen[-1]) <= len(seen[0]) :
        E("EM groups written mid-run not visible to external reader: %s" % seen)
if errs:
    print("\n".join(errs)); sys.exit(1)
print("ok")
EOF

run_probe() {  # run_probe NAME NP INPUT THRESHOLDS
  local name=$1 np=$2 inp=$3 thr=$4
  local d="$P/$name"
  local base; base=$(basename "$inp" .inp)
  ( cd "$d"
    export VPROBE_TIMES="$thr" VPROBE_CMD="python3 $P/snap.py" \
           VPROBE_H5="$d/${base}_output/${base}.h5" VPROBE_OUT="$d/probe.jsonl" VPROBE_FDLOG="$d/fd"
    timeout 600 mpirun -n "$np" "$EXE" "$inp" > "$d/run.log" 2>&1 )
}

# ---------------------------------------------------------------------------
# 1. Heat-conduction run, 2 ranks, outputs at t = 0, 0.25, ..., 1.0
# ---------------------------------------------------------------------------
mkdir -p "$P/heat"
cat > "$P/heat/heat.inp" <<EOF
H5 OUTPUT LIFECYCLE PROBE

&MESH
  x_axis%coarse_grid = 0.0, 1.0
  x_axis%intervals   = 4
  y_axis%coarse_grid = 0.0, 1.0
  y_axis%intervals   = 4
  z_axis%coarse_grid = 0.0, 1.0
  z_axis%intervals   = 4
/

&OUTPUTS
  output_t  = 0.0, 1.0
  output_dt = 0.25
/

&PHYSICS
  materials = 'stuff'
  heat_transport = .true.
/

&DIFFUSION_SOLVER
  abs_temp_tol       = 0.0
  rel_temp_tol       = 1.0e-4
  abs_enthalpy_tol   = 0.0
  rel_enthalpy_tol   = 1.0e-4
  nlk_tol            = 0.05
  nlk_preconditioner = 'ssor'
/

&NUMERICS
  dt_constant = 0.05
/

&FUNCTION
  name = 'probe'
  type = 'library'
  library_path = '$P/libprobe.so'
  library_symbol = 'probe_hook'
/

&THERMAL_BC
  name = 'all sides'
  type = 'flux'
  face_set_ids = 1, 2, 3, 4, 5, 6
  flux_func = 'probe'
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_name = 'stuff'
  temperature = 1.0
/

&MATERIAL
  name = 'stuff'
  density = 4.0
  specific_heat = 0.5
  conductivity = 1.0
/
EOF
echo "== heat-conduction probe run"
run_probe heat 2 heat.inp "0.3,0.55,0.8" || { tail -40 "$P/heat/run.log"; fail "heat-conduction run did not terminate normally"; }
python3 "$P/snap.py" final "$P/heat/heat_output/heat.h5" "$P/heat/final.json"
python3 "$P/check.py" heat "$P/heat" 2 3 || fail "heat-conduction output lifecycle check"

# ---------------------------------------------------------------------------
# 2. Induction-heating run (em1 setup), 2 ranks; EM Joule data written mid-run
# ---------------------------------------------------------------------------
mkdir -p "$P/em"
cp "$TSRC"/test/em1/*.gen "$P/em/"
python3 - "$TSRC/test/em1/em1.inp" "$P/em/em.inp" "$P/libprobe.so" <<'EOF'
import sys, re
s = open(sys.argv[1]).read()
new, n = re.subn(r"(&THERMAL_BC.*?face_set_ids\s*=\s*1\s*\n)\s*flux\s*=\s*0\.0\s*\n", r"\1  flux_func = 'probe'\n", s, flags=re.S)
assert n == 1, "could not adapt em1 input"
new += "\n&FUNCTION\n  name = 'probe'\n  type = 'library'\n  library_path = '%s'\n  library_symbol = 'probe_hook'\n/\n" % sys.argv[3]
open(sys.argv[2], "w").write(new)
EOF
echo "== induction-heating probe run"
run_probe em 2 em.inp "12,30,60,80" || { tail -40 "$P/em/run.log"; fail "induction-heating run did not terminate normally"; }
python3 "$P/snap.py" final "$P/em/em_output/em.h5" "$P/em/final.json"
python3 "$P/check.py" em "$P/em" 2 4 || fail "induction-heating output lifecycle check"

# ---------------------------------------------------------------------------
# 3. Abnormal termination (TLS_fatal) mid-run must still exit cleanly and leave
#    a readable output file containing the series written so far.
# ---------------------------------------------------------------------------
mkdir -p "$P/fatal"
cp "$P/heat/heat.inp" "$P/fatal/heat.inp"
echo "== abnormal-termination run"
set +e
( cd "$P/fatal"; VPROBE_FATAL_T=0.6 VPROBE_NOFATAL="$P/fatal/nofatal" timeout 600 mpirun -n 1 "$EXE" heat.inp > run.log 2>&1 )
rc=$?
set -e
if [[ -f $P/fatal/nofatal ]]; then
  echo "note: TLS_fatal symbol not found; abnormal-termination check skipped"
else
  grep -q "verification probe requested abort" "$P/fatal/run.log" || { tail -30 "$P/fatal/run.log"; fail "abort was not triggered"; }
  if [[ $rc -eq 0 || $rc -ge 124 ]]; then
    tail -30 "$P/fatal/run.log"; fail "abnormal termination did not exit cleanly (rc=$rc)"
  fi
  python3 - "$P/fatal/heat_output/heat.h5" <<'EOF' || fail "output file after abnormal termination"
import sys, h5py
with h5py.File(sys.argv[1], "r") as f:
    s = f["Simulations/MAIN/Series Data"]
    n = len(s)
    assert n >= 3, "expected the 3 series written before the abort, got %d" % n
    assert sorted(s) == ["Series %d" % i for i in range(1, n + 1)], sorted(s)
print("ok")
EOF
fi

# ---------------------------------------------------------------------------
# 4. Existing regression tests that read the HDF5 output back.
# ---------------------------------------------------------------------------
echo "== regression tests"
SEL='^(em1|em2|ds1|RestartSuite|ustruc1)$'
n=$(/opt/truchas-tools/test-truchas.sh -R "$SEL" -N 2>/dev/null | grep -cE "Test +#") || true
[[ $n -eq 5 ]] || fail "expected 5 regression tests to be selected, found $n"
TEST_JOBS=5 /opt/truchas-tools/test-truchas.sh -R "$SEL" > "$SCRATCH/ctest.log" 2>&1 \
  || { grep -E "Test +#|Failed" "$SCRATCH/ctest.log"; fail "regression tests failed"; }
grep -E "Test +#" "$SCRATCH/ctest.log"

echo PASS
