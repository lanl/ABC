#!/bin/bash
# Hidden check: solid-fraction plot files written while loading the material database.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/truchas" && ! -d "$SRC/src/truchas" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/src/truchas/materials/material_factory.F90" ]] || fail "not a Truchas source tree: $SRC"

export OMPI_FC=gfortran-11 OMPI_CC=gcc-11 OMPI_CXX=g++-11
export OMPI_MCA_rmaps_base_oversubscribe=1 OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

W="$SCRATCH/w"
mkdir -p "$W/obj" "$W/mod" "$W/src"
cp -a "$SRC/src/truchas" "$SRC/src/packages" "$W/src/" || fail "copy failed"
S="$W/src"

# Compatibility with the Petaca version installed in this image (no parameter_list%name()).
sed -i -E 's/\b(plist|params)%name\(\)/\1%path()/g' "$S"/truchas/materials/*.F90

# ---- PGSLib (needed by parallel_communication) ----
cmake -S "$S/packages/pgslib" -B "$W/pg" -G Ninja -DCMAKE_C_COMPILER=mpicc \
  -DCMAKE_Fortran_COMPILER=mpifort -DENABLE_MPI=ON -DCMAKE_BUILD_TYPE=Release > "$W/pg.log" 2>&1 \
  || { tail -n 30 "$W/pg.log"; fail "pgslib configure failed"; }
cmake --build "$W/pg" > "$W/pgb.log" 2>&1 || { tail -n 30 "$W/pgb.log"; fail "pgslib build failed"; }

# ---- Module dependency closure of the material factory ----
cat > "$W/closure.py" <<'PY'
import re, os, sys
root = sys.argv[1]; targets = sys.argv[2:]
modfile = {}; uses = {}
skip = re.compile(r'/(test|Test|testing|tests)(/|$)')
for d, dirs, fs in os.walk(root):
    dirs.sort()
    if skip.search(d): continue
    for f in sorted(fs):
        if not f.endswith(('.F90', '.f90')): continue
        p = os.path.join(d, f)
        s = open(p, errors='ignore').read()
        for m in re.findall(r'^[ \t]*module[ \t]+(\w+)[ \t]*(?:!.*)?$', s, re.M | re.I):
            if m.lower() != 'procedure': modfile.setdefault(m.lower(), p)
        uses[p] = set(u.lower() for u in re.findall(r'^[ \t]*use[ \t]*(?:,[ \t]*\w+[ \t]*::)?[ \t]*(\w+)', s, re.M | re.I))
seen = []
def visit(p, stack=()):
    if p in seen or p in stack: return
    for u in sorted(uses.get(p, ())):
        q = modfile.get(u)
        if q and q != p: visit(q, stack + (p,))
    seen.append(p)
for t in targets: visit(t)
for p in seen: print(p)
PY
python3 "$W/closure.py" "$S" "$S/truchas/materials/material_factory.F90" \
  "$S/truchas/materials/phase_change_factory.F90" \
  "$S/truchas/communication/parallel_util_module.F90" \
  "$S/truchas/utilities/truchas_env.F90" \
  "$S/truchas/distributed_mesh/parallel_communication.F90" \
  "$S/truchas/utilities/truchas_logging_services.F90" > "$W/files.txt" || fail "dependency scan failed"

DEFS="-DENABLE_DYNAMIC_LOADING -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DGNU_ISSUE437 -DGNU_PR49213 -DGNU_PR69563 -DGNU_PR86277 -DGNU_PR98141 -DNO_2008_LHS_POLY_REALLOC -DNDEBUG"
FFLAGS="-cpp -ffree-line-length-none -fimplicit-none -O1 -g $DEFS -J$W/mod -I$W/mod -I$W/pg/include -I$S/truchas/utilities -I$TPL/lib -I$TPL/include"
i=0
while read -r f; do
  case "$f" in */packages/pgslib/*) continue;; esac
  i=$((i+1))
  mpifort $FFLAGS -I"$(dirname "$f")" -c "$f" -o "$W/obj/$(printf %04d $i)_$(basename "$f" .F90).o" > "$W/cc.log" 2>&1 \
    || { cat "$W/cc.log" | head -n 40; fail "compile failed: ${f#$S/}"; }
done < "$W/files.txt"
for c in utilities/make_directory.c truchasio/scorpio_ext.c; do
  [[ -f "$S/truchas/$c" ]] && mpicc -O1 -I"$TPL/include" -c "$S/truchas/$c" -o "$W/obj/c_$(basename $c .c).o" > /dev/null 2>&1 || true
done

# ---- Driver ----
cat > "$W/frac_driver.F90" <<'F90'
program frac_driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64, error_unit
  use parameter_list_type
  use material_database_type
  use material_factory, only: load_material_database
  use phase_change_class
  use phase_change_factory, only: alloc_phase_change
  use truchas_env, only: output_dir, prefix
  use truchas_logging_services, only: TLS_initialize, TLS_finalize
  use parallel_util_module, only: parallel_init
  use parallel_communication, only: init_parallel_communication, halt_parallel_communication, this_PE, is_IOP
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH
  implicit none

  character(len=PGSLib_CL_MAX_TOKEN_LENGTH), dimension(:), pointer :: argv
  type(parameter_list), target :: params
  type(parameter_list), pointer :: m, p, q
  type(material_database) :: matl_db
  integer :: stat
  character(:), allocatable :: errmsg
  character(512) :: base
  real(r8) :: table(2,5)

  call parallel_init(argv)
  call init_parallel_communication()

  call get_command_argument(1, base)
  if (is_IOP) then
    output_dir = trim(base) // '/out_iop/'
  else
    output_dir = trim(base) // '/out_other/'
  end if
  prefix = trim(base) // '/logs/run'
  call TLS_initialize

  m => params%sublist('alloy')
  p => m%sublist('phases')
  q => p%sublist('liquid')
  q => p%sublist('solid')
  p => m%sublist('phase-changes')
  q => p%sublist('solid:liquid')
  call q%set('solidus-temp', 512.5_r8)
  call q%set('liquidus-temp', 631.0_r8)
  call q%set('latent-heat', 1.0_r8)

  m => params%sublist('plain stuff')
  p => m%sublist('properties')

  m => params%sublist('steel')
  p => m%sublist('phases')
  q => p%sublist('gamma')
  q => p%sublist('liquid metal')
  q => p%sublist('alpha  beta')
  p => m%sublist('phase-changes')
  q => p%sublist('gamma:liquid metal')
  call q%set('solidus-temp', 903.0_r8)
  call q%set('liquidus-temp', 1017.0_r8)
  q => p%sublist('alpha  beta:gamma')
  table(1,:) = [700.0_r8, 715.0_r8, 740.0_r8, 770.0_r8, 810.0_r8]
  table(2,:) = [1.0_r8, 0.85_r8, 0.4_r8, 0.1_r8, 0.0_r8]
  call q%set('solid-frac-table', table)

  call load_material_database(matl_db, params, stat, errmsg)
  if (stat /= 0) then
    write(error_unit,'(a)') 'load_material_database failed: ' // errmsg
    error stop 2
  end if

  if (is_IOP) then
    m => params%sublist('alloy')
    p => m%sublist('phase-changes')
    call write_ref(p%sublist('solid:liquid'), trim(base)//'/ref/solid.ref')
    m => params%sublist('steel')
    p => m%sublist('phase-changes')
    call write_ref(p%sublist('alpha  beta:gamma'), trim(base)//'/ref/alpha__beta.ref')
    call write_ref(p%sublist('gamma:liquid metal'), trim(base)//'/ref/gamma.ref')
  end if

  call TLS_finalize
  call halt_parallel_communication()

contains

  subroutine write_ref(plist, file)
    type(parameter_list), pointer :: plist
    character(*), intent(in) :: file
    class(phase_change), allocatable :: pc
    integer :: lun, j, stat
    character(:), allocatable :: errmsg
    real(r8) :: t, tsol, tliq
    call alloc_phase_change(pc, plist, stat, errmsg)
    if (stat /= 0) error stop 3
    tsol = pc%solidus_temp()
    tliq = pc%liquidus_temp()
    open(newunit=lun, file=file, status='replace', action='write')
    do j = 0, 100
      t = tsol + j*((tliq-tsol)/100)
      write(lun,'(2es25.16)') t, pc%solid_frac(t)
    end do
    close(lun)
  end subroutine

end program

subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,*) 'assertion failed: ', file, line
  error stop 9
end subroutine
F90

LIBS="-L$TPL/lib -Wl,-rpath,$TPL/lib -lpetaca -lyajl -ldl"
[[ -f "$TPL/lib/libscorpio.so" ]] && LIBS="$LIBS -lscorpio"
[[ -f "$TPL/lib/libtruchas-hdf5.so" ]] && LIBS="$LIBS -ltruchas-hdf5"
mpifort -cpp -O1 -g -ffree-line-length-none -J"$W/mod" -I"$W/mod" -I"$W/pg/include" -I"$TPL/lib" \
  "$W/frac_driver.F90" "$W"/obj/*.o "$W/pg/src/interface/libpgslib_fe.a" "$W/pg/src/par-src/libpgslib-par.a" \
  $LIBS -o "$W/drv" > "$W/link.log" 2>&1 || { head -n 40 "$W/link.log"; fail "driver build failed"; }

RUN="$W/run"
mkdir -p "$RUN/out_iop" "$RUN/out_other" "$RUN/ref" "$RUN/logs"
( cd "$RUN" && timeout 300 mpirun -np 2 "$W/drv" "$RUN" ) > "$W/run.log" 2>&1 \
  || { tail -n 40 "$W/run.log"; fail "driver run failed"; }

python3 - "$RUN" <<'PY' || fail "output check failed"
import sys, os, glob, math
run = sys.argv[1]
iop = os.path.join(run, 'out_iop'); other = os.path.join(run, 'out_other')

def read_table(path):
    rows = []
    for line in open(path):
        s = line.strip()
        if not s or s.startswith('#'): continue
        parts = s.replace(',', ' ').split()
        if len(parts) != 2:
            raise SystemExit('%s: expected 2 columns, got: %r' % (os.path.basename(path), line))
        try:
            rows.append(tuple(float(x.replace('D', 'E').replace('d', 'e')) for x in parts))
        except ValueError:
            raise SystemExit('%s: non-numeric line: %r' % (os.path.basename(path), line))
    return rows

expected = {'solid-frac.dat': 'solid.ref', 'alpha__beta-frac.dat': 'alpha__beta.ref',
            'gamma-frac.dat': 'gamma.ref'}
present = sorted(os.path.basename(p) for p in glob.glob(os.path.join(iop, '*-frac.dat')))
if sorted(expected) != present:
    raise SystemExit('expected plot files %s in output dir, found %s' % (sorted(expected), present))
stray = glob.glob(os.path.join(other, '*'))
if stray:
    raise SystemExit('non-I/O rank wrote files: %s' % [os.path.basename(p) for p in stray])

def hermite(t, tlo, thi):
    if t <= tlo: return 1.0
    if t >= thi: return 0.0
    z = (thi - t) / (thi - tlo)
    return z * z * (3 - 2 * z)

for fn, rf in expected.items():
    got = read_table(os.path.join(iop, fn))
    ref = read_table(os.path.join(run, 'ref', rf))
    if len(got) != 101:
        raise SystemExit('%s: expected 101 data rows, got %d' % (fn, len(got)))
    for j, ((tg, fg), (tr, fr)) in enumerate(zip(got, ref)):
        if abs(tg - tr) > 1e-5 * abs(tr):
            raise SystemExit('%s row %d: temperature %r, expected %r' % (fn, j, tg, tr))
        if abs(fg - fr) > max(2e-6, 1e-5 * abs(fr)):
            raise SystemExit('%s row %d: solid fraction %r, expected %r' % (fn, j, fg, fr))
    if not (got[0][1] == 1.0 or abs(got[0][1] - 1) < 1e-6) or abs(got[-1][1]) > 1e-6:
        raise SystemExit('%s: end-point fractions wrong' % fn)

for fn, (tlo, thi) in {'solid-frac.dat': (512.5, 631.0), 'gamma-frac.dat': (903.0, 1017.0)}.items():
    got = read_table(os.path.join(iop, fn))
    for j, (t, f) in enumerate(got):
        texp = tlo + j * (thi - tlo) / 100
        if abs(t - texp) > 1e-5 * abs(texp) or abs(f - hermite(texp, tlo, thi)) > max(2e-6, 1e-5 * abs(f)):
            raise SystemExit('%s row %d: (%r, %r) inconsistent with smooth model' % (fn, j, t, f))
t = read_table(os.path.join(iop, 'alpha__beta-frac.dat'))
if abs(t[0][0] - 700) > 1e-3 or abs(t[-1][0] - 810) > 1e-3:
    raise SystemExit('tabular phase change interval wrong')
print('all plot files OK')
PY

echo PASS
