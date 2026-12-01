#!/bin/bash
set -uo pipefail

fail() { echo "verify: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
elif [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
else
  fail "cannot locate Truchas source tree under $WS"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1
B="$TRUCHAS_BUILD_DIR"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { tail -40 "$SCRATCH/build.log"; fail "build failed"; }

EXE="$B/src/truchas/t-linux.x86_64.gnu"
if [[ ! -x "$EXE" ]]; then
  EXE="$(ls "$B"/src/truchas/t-* 2>/dev/null | head -1)"
fi
[[ -x "$EXE" ]] || fail "truchas executable not found"

DECK_SRC="$SRC/test/waveguide/wg1.inp"
[[ -f "$DECK_SRC" ]] || fail "waveguide deck missing"
RUN="$SCRATCH/run"; mkdir -p "$RUN"

# Strip every active SOLVER_TYPE assignment (keep everything else).
python3 - "$DECK_SRC" "$RUN" <<'PY' || fail "deck preparation failed"
import re, sys, os
src, run = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines()
pat = re.compile(r"^\s*solver_type\s*=", re.I)
base = [l for l in lines if not pat.match(l)]
def with_type(val):
    out = []
    for l in base:
        out.append(l)
        if re.match(r"^\s*&fdme_solver\b", l, re.I):
            out.append("  solver_type = '%s'" % val)
    return "\n".join(out) + "\n"
open(os.path.join(run, "nodef.inp"), "w").write("\n".join(base) + "\n")
open(os.path.join(run, "explicit.inp"), "w").write(with_type("minres"))
open(os.path.join(run, "bogus.inp"), "w").write(with_type("not-a-solver"))
open(os.path.join(run, "mumps.inp"), "w").write(with_type("mumps"))
PY

cd "$RUN"
runtr() { timeout 300 mpiexec -n 2 "$EXE" -f -o:"$1_output" "$1.inp" > "$1.stdout" 2>&1; }

# 1. Deck without SOLVER_TYPE must run to completion.
runtr nodef || { tail -30 nodef.stdout; fail "run without SOLVER_TYPE failed"; }
[[ -f nodef_output/nodef.h5 ]] || fail "no output from run without SOLVER_TYPE"

# 2. Same deck with explicit solver_type='minres'.
runtr explicit || { tail -30 explicit.stdout; fail "run with explicit minres failed"; }
[[ -f explicit_output/explicit.h5 ]] || fail "no output from explicit minres run"

# 3. Invalid and unsupported values must still abort.
if runtr bogus; then fail "invalid SOLVER_TYPE was accepted"; fi
if grep -q "MUMPS\|mumps" "$B/CMakeCache.txt" && grep -q "^USE_MUMPS:BOOL=ON" "$B/CMakeCache.txt"; then
  :
else
  if runtr mumps; then fail "SOLVER_TYPE='mumps' accepted in a build without MUMPS"; fi
fi

# 4. Compare fields: default run must equal explicit minres run, and be physically sane.
PYTHONPATH="$B/src/python" python3 - <<'PY' || fail "field comparison failed"
import numpy as np, sys
import truchas
def em(fn):
    d = truchas.TruchasData(fn)
    return d.em_data()
A = em("nodef_output/nodef.h5"); E = em("explicit_output/explicit.h5")
fa = np.asarray(A.field("|E|")); fe = np.asarray(E.field("|E|"))
x = np.asarray(E.centroids())
if fa.shape != fe.shape: print("shape mismatch"); sys.exit(1)
f = 2.45e9; d = 0.2; aa = 3.4*0.0254; b = 1.7*0.0254; epsr = 4+0.1j; p = 100.0
c = 299792458; mu0 = 4*np.pi*1e-7; om = 2*np.pi*f; k0 = om/c
h0 = np.sqrt(k0**2-np.pi**2/aa**2); h1 = np.sqrt(epsr*k0**2-np.pi**2/aa**2)
r01 = (h0-h1)/(h0+h1); r10 = -r01; t01 = 2*h0/(h0+h1); t10 = 2*h1/(h0+h1)
r = r01 - t01*t10*np.exp(2j*h1*d)/(1+r10*np.exp(2j*h1*d))
A1 = (1+r)/(1-np.exp(2j*h1*d)); B1 = (1+r)/(1-np.exp(-2j*h1*d))
E0 = np.sqrt((4*p/(aa*b))*(k0*mu0*c/h0))
step = lambda s: 0.5*(1+np.tanh(s/0.01))
X, Z = x[:,0], x[:,2]
Eyl = E0*np.cos(np.pi*X/aa)*(np.exp(1j*h0*Z)+r*np.exp(-1j*h0*Z))
Eyr = E0*np.cos(np.pi*X/aa)*(A1*np.exp(1j*h1*Z)+B1*np.exp(-1j*h1*Z))
Ey = np.abs(step(-Z)*Eyl + step(Z)*Eyr)
Emax = np.max(Ey)
d1 = np.max(np.abs(fa-fe)); print("default vs explicit minres max diff:", d1, "Emax", Emax)
if not d1 <= 1e-9*Emax: sys.exit(1)
d2 = np.max(np.abs(fa[:,1]-Ey)); print("default vs analytic Ey max diff:", d2)
if not d2 <= 0.25*Emax: sys.exit(1)
if np.max(np.abs(fa[:,0])) > 0.25*Emax or np.max(np.abs(fa[:,2])) > 0.25*Emax: sys.exit(1)
PY

# 5. fdme_solver%init called directly with a parameter list lacking "solver-type".
UT="$SCRATCH/ut"; mkdir -p "$UT"; cd "$UT"
cat > t.F90 <<'F90'
program t
  use parallel_communication
  use truchas_env, only: prefix, overwrite_output
  use truchas_logging_services
  use parameter_list_type
  use simpl_mesh_factory
  use fdme_solver_type
  implicit none
  type(parameter_list) :: mparams, p1, p2
  type(parameter_list), pointer :: pl
  type(simpl_mesh), pointer :: mesh
  type(fdme_solver) :: s1, s2
  integer :: stat
  character(:), allocatable :: errmsg
  call init_parallel_communication
  prefix = 'ut'; overwrite_output = .true.
  call TLS_initialize
  pl => mparams%sublist('x-axis'); call pl%set('coarse-grid',[0.0d0,1.0d0]); call pl%set('intervals',[2])
  pl => mparams%sublist('y-axis'); call pl%set('coarse-grid',[0.0d0,1.0d0]); call pl%set('intervals',[2])
  pl => mparams%sublist('z-axis'); call pl%set('coarse-grid',[0.0d0,1.0d0]); call pl%set('intervals',[2])
  mesh => new_simpl_mesh(mparams, stat, errmsg)
  if (stat /= 0) then
    print '(2a)', 'MESHERR ', errmsg
    stop 3
  end if
  pl => p1%sublist('bc')
  pl => p1%sublist('precon'); call pl%set('type','none')
  call s1%init(mesh, p1, stat, errmsg)
  if (stat /= 0) then
    print '(2a)', 'RESULT_DEFAULT FAIL ', errmsg
  else
    print '(a)', 'RESULT_DEFAULT OK'
  end if
  pl => p2%sublist('bc')
  pl => p2%sublist('precon'); call pl%set('type','none')
  call p2%set('solver-type','not-a-solver')
  call s2%init(mesh, p2, stat, errmsg)
  if (stat /= 0) then
    print '(a)', 'RESULT_BOGUS REJECTED'
  else
    print '(a)', 'RESULT_BOGUS ACCEPTED'
  end if
  call halt_parallel_communication
end program
F90
FC="$(grep '^CMAKE_Fortran_COMPILER:' "$B/CMakeCache.txt" | cut -d= -f2)"
[[ -n "$FC" ]] || FC=gfortran-11
OMPI_FC="$FC" mpif90 -I"$B/modules" -I"$TRUCHAS_TPL_DIR/lib" -I"$TRUCHAS_TPL_DIR/include" -ffree-line-length-none \
  t.F90 -o t -Wl,-rpath,"$B/src/truchas:$TRUCHAS_TPL_DIR/lib" -L"$B/src/truchas" -ltruchas \
  -L"$TRUCHAS_TPL_DIR/lib" -lpetaca > ut_build.log 2>&1 || { cat ut_build.log; fail "unit driver build failed"; }
timeout 120 mpiexec -n 1 ./t > ut.out 2>&1 || { cat ut.out; fail "unit driver crashed"; }
cat ut.out
grep -q '^RESULT_DEFAULT OK' ut.out || fail "fdme_solver init without solver-type did not succeed"
grep -q '^RESULT_BOGUS REJECTED' ut.out || fail "fdme_solver init accepted an invalid solver-type"

echo PASS
exit 0
