#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "ERROR: $*"; echo FAIL; exit 1; }

if [[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]]; then
  TSRC="$SRC"
elif [[ -f "$SRC/truchas/CMakeLists.txt" ]]; then
  TSRC="$SRC/truchas"
else
  fail "cannot locate Truchas source under $SRC"
fi

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build libtruchas"
/opt/truchas-tools/build-truchas.sh --target truchas > "$SCRATCH/build.log" 2>&1 || { grep -iE "error" -A5 "$SCRATCH/build.log" | head -60; fail "build failed"; }

B="$TRUCHAS_BUILD_DIR"
LIBDIR="$(dirname "$(find "$B" -name 'libtruchas.so' -print -quit)")"
[[ -n "$LIBDIR" && -f "$LIBDIR/libtruchas.so" ]] || fail "libtruchas.so not found"

D="$SCRATCH/drv"; mkdir -p "$D"
cat > "$D/drv.F90" <<'FEOF'
program drv
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parameter_list_type
  use parallel_communication, only: init_parallel_communication, halt_parallel_communication, this_pe
  use truchas_logging_services
  use truchas_env, only: prefix, overwrite_output
  use viscoplastic_model_namelist, only: read_viscoplastic_model_namelists
  use viscoplastic_material_model_types
  implicit none
  type(parameter_list) :: params
  type(parameter_list), pointer :: plist
  class(viscoplastic_material_model), allocatable :: m
  integer :: lun, i, j, k
  character(8) :: names(5) = [character(8) :: 'p1', 'p2', 'p3', 'p4', 'p5']
  real(r8) :: temps(3) = [500.0_r8, 650.0_r8, 900.0_r8]
  real(r8) :: stresses(2) = [2.0e6_r8, 5.0e5_r8]
  real(r8) :: a, b, c
  call init_parallel_communication
  prefix = 'drv'
  overwrite_output = .true.
  call TLS_initialize
  lun = 10
  open(unit=lun, file='input.inp', action='read', status='old')
  call read_viscoplastic_model_namelists(lun, params)
  close(lun)
  do i = 1, size(names)
    if (.not.params%is_sublist(trim(names(i)))) then
      write(*,'(a,1x,i0,1x,a)') 'MISSING', this_pe, trim(names(i))
      cycle
    end if
    plist => params%sublist(trim(names(i)))
    call alloc_viscoplastic_material_model(plist, m)
    do j = 1, size(temps)
      do k = 1, size(stresses)
        a = m%strain_rate(stresses(k), temps(j))
        b = m%strain_rate_precon(stresses(k), temps(j))
        call m%set_temperature(temps(j))
        c = m%strain_rate(stresses(k))
        write(*,'(a,1x,i0,1x,a,5(1x,es24.16))') 'RESULT', this_pe, trim(names(i)), temps(j), stresses(k), a, b, c
      end do
    end do
    deallocate(m)
  end do
  call halt_parallel_communication
end program
FEOF

# p1: Tref in Kelvin->Celsius style offset; p2: same, Tref omitted;
# p3: explicit Tref=0; p4: negative Tref; p5: Q=0 with Tref set (no temperature dependence)
cat > "$D/input.inp" <<'IEOF'
&VISCOPLASTIC_MODEL
  phase = 'p1'
  model = 'power law'
  pwr_law_a = 1e-12
  pwr_law_n = 1.5
  pwr_law_q = 2.0e4
  pwr_law_r = 8.314
  pwr_law_tref = 273.15
/
&VISCOPLASTIC_MODEL
  phase = 'p2'
  model = 'power law'
  pwr_law_a = 1e-12
  pwr_law_n = 1.5
  pwr_law_q = 2.0e4
  pwr_law_r = 8.314
/
&VISCOPLASTIC_MODEL
  phase = 'p3'
  model = 'power law'
  pwr_law_a = 3e-10
  pwr_law_n = 2.0
  pwr_law_q = 1.5e4
  pwr_law_r = 8.314
  pwr_law_tref = 0.0
/
&VISCOPLASTIC_MODEL
  phase = 'p4'
  model = 'power law'
  pwr_law_a = 3e-10
  pwr_law_n = 0.75
  pwr_law_q = 3.0e4
  pwr_law_r = 8.314
  pwr_law_tref = -120.0
/
&VISCOPLASTIC_MODEL
  phase = 'p5'
  model = 'power law'
  pwr_law_a = 1e-12
  pwr_law_n = 0.5
  pwr_law_q = 0
  pwr_law_r = 1
  pwr_law_tref = 400.0
/
IEOF

echo "== compile driver"
FFLAGS=(-O0 -ffree-line-length-none -I"$B/modules" -I"$TRUCHAS_TPL_DIR/lib" -I"$TRUCHAS_TPL_DIR/include")
LIBS=(-L"$LIBDIR" -ltruchas -L"$TRUCHAS_TPL_DIR/lib" -lpetaca -Wl,-rpath,"$LIBDIR" -Wl,-rpath,"$TRUCHAS_TPL_DIR/lib")
( cd "$D" && OMPI_FC=gfortran-11 mpif90 "${FFLAGS[@]}" drv.F90 -o drv "${LIBS[@]}" ) > "$SCRATCH/drv_build.log" 2>&1 \
  || { cat "$SCRATCH/drv_build.log" | head -40; fail "driver failed to compile (required interfaces changed?)"; }

echo "== run driver on 2 ranks"
MPIFLAGS=()
mpiexec --help 2>&1 | grep -q oversubscribe && MPIFLAGS+=(--oversubscribe)
[[ $(id -u) -eq 0 ]] && MPIFLAGS+=(--allow-run-as-root)
( cd "$D" && timeout 120 mpiexec "${MPIFLAGS[@]}" -n 2 ./drv ) > "$SCRATCH/run.log" 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then
  tail -30 "$SCRATCH/run.log"
  fail "driver run failed (rc=$rc)"
fi

python3 - "$SCRATCH/run.log" <<'PEOF'
import sys, math
params = {
  'p1': dict(A=1e-12, n=1.5,  Q=2.0e4, R=8.314, T0=273.15),
  'p2': dict(A=1e-12, n=1.5,  Q=2.0e4, R=8.314, T0=0.0),
  'p3': dict(A=3e-10, n=2.0,  Q=1.5e4, R=8.314, T0=0.0),
  'p4': dict(A=3e-10, n=0.75, Q=3.0e4, R=8.314, T0=-120.0),
  'p5': dict(A=1e-12, n=0.5,  Q=0.0,   R=1.0,   T0=400.0),
}
rows = {}
bad = 0
for line in open(sys.argv[1]):
    f = line.split()
    if f and f[0] == 'MISSING':
        print('missing model for phase', f[2], 'on rank', f[1]); bad += 1
    if len(f) == 8 and f[0] == 'RESULT':
        rank, ph = int(f[1]), f[2]
        T, s, a, b, c = map(float, f[3:])
        rows.setdefault(rank, []).append((ph, T, s, a, b, c))
if sorted(rows) != [1, 2]:
    print('expected output from ranks 1 and 2, got', sorted(rows)); sys.exit(1)
def close(x, y, rtol=1e-10):
    return abs(x - y) <= rtol * max(abs(x), abs(y)) + 1e-300
for rank, lst in sorted(rows.items()):
    if len(lst) != 5 * 3 * 2:
        print('rank', rank, 'unexpected number of results', len(lst)); bad += 1
    for ph, T, s, a, b, c in lst:
        p = params[ph]
        arr = math.exp(-p['Q'] / (p['R'] * (T - p['T0'])))
        ea = p['A'] * s**p['n'] * arr
        eb = p['A'] * arr * p['n'] * s**(p['n'] - 1)
        for nm, got, exp in (('strain_rate(stress,T)', a, ea), ('strain_rate_precon', b, eb), ('set_temperature+strain_rate(stress)', c, ea)):
            if not close(got, exp):
                print(f'rank {rank} phase {ph} T={T} s={s}: {nm} = {got:.10e}, expected {exp:.10e}')
                bad += 1
print('mismatches:', bad)
sys.exit(1 if bad else 0)
PEOF
[[ $? -eq 0 ]] || fail "numerical check failed"

echo PASS
exit 0
