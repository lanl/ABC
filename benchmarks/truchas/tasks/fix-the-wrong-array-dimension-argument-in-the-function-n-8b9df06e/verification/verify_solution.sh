#!/bin/bash
# Hidden verifier: FUNCTION namelist TABULAR data must use all supplied points.
# Compiles the tree's real FUNCTION-namelist reader and scalar-function modules
# against small serial stubs (MPI broadcast / logging), then drives it with
# input files and checks evaluated function values and fatal-error behaviour.
set -uo pipefail

fail() { echo "reason: $*"; echo FAIL; exit 1; }

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$WS/src/truchas/functions" ]]; then
  ROOT="$WS"
elif [[ -d "$WS/truchas/src/truchas/functions" ]]; then
  ROOT="$WS/truchas"
else
  fail "cannot locate Truchas source tree under $WS"
fi
S="$ROOT/src/truchas"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
cd "$SCRATCH" || fail "scratch"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran

cat > stubs.F90 <<'EOF'
module parallel_communication
  implicit none
  logical, parameter :: is_IOP = .true.
  integer, parameter :: nPE = 1, this_PE = 1
contains
  subroutine broadcast(x)
    type(*), intent(in) :: x(..)
  end subroutine
end module
module truchas_logging_services
  implicit none
contains
  subroutine TLS_info(msg)
    character(*), intent(in) :: msg
  end subroutine
  subroutine TLS_warn(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'VERIFY_WARN: ', msg
  end subroutine
  subroutine TLS_error(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'VERIFY_ERROR: ', msg
  end subroutine
  subroutine TLS_fatal(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'VERIFY_FATAL: ', msg
    flush(6)
    error stop 3
  end subroutine
  subroutine TLS_panic(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'VERIFY_PANIC: ', msg
    flush(6)
    error stop 4
  end subroutine
end module
subroutine f90_assert(file, line)
  use truchas_logging_services
  character(*), intent(in) :: file
  integer, intent(in) :: line
  character(512) :: s
  write(s,'(a,":",i0)') 'Assertion failed at '//file, line
  call TLS_panic(trim(s))
end subroutine
EOF

cat > driver.F90 <<'EOF'
program driver
  use kinds, only: r8
  use function_namelist
  use scalar_func_class
  implicit none
  class(scalar_func), allocatable :: f
  character(256) :: inp, name, line
  integer :: lun, ios, nx, i
  real(r8) :: x(4)
  call get_command_argument(1, inp)
  open(newunit=lun, file=trim(inp), status='old', action='read')
  call read_function_namelists(lun)
  close(lun)
  write(*,'(a)') 'VERIFY_READ_OK'
  call get_command_argument(2, inp)
  if (len_trim(inp) == 0) stop
  open(newunit=lun, file=trim(inp), status='old', action='read')
  do
    read(lun,'(a)',iostat=ios) line
    if (ios /= 0) exit
    read(line,*) name, nx, (x(i), i=1,nx)
    call lookup_func(trim(name), f)
    if (.not.allocated(f)) then
      write(*,'(2a)') 'VERIFY_NOFUNC ', trim(name)
      cycle
    end if
    write(*,'(a,1x,a,1x,es24.16)') 'VERIFY_EVAL', trim(name), f%eval(x(1:nx))
  end do
end program
EOF

FILES=(
  "$S/utilities/kinds.F90"
  "$S/utilities/string_utilities.F90"
  stubs.F90
  "$S/utilities/input_utilities.F90"
  "$S/functions/scalar_func_class.F90"
  "$S/functions/scalar_func_map_type.F90"
  "$S/functions/const_scalar_func_type.F90"
  "$S/functions/fptr_scalar_func_type.F90"
  "$S/functions/poly_scalar_func_type.F90"
  "$S/functions/mpoly_scalar_func_type.F90"
  "$S/functions/tabular_scalar_func_type.F90"
  "$S/functions/scalar_func_factories.F90"
  "$S/functions/function_namelist.F90"
  driver.F90
)
for f in "${FILES[@]}"; do [[ -f "$f" ]] || fail "missing source $f"; done

if ! $FC -cpp -I"$S/utilities" -I/opt/truchas-tpl/lib -ffree-line-length-none -O0 \
     "${FILES[@]}" -L/opt/truchas-tpl/lib -lpetaca -Wl,-rpath,/opt/truchas-tpl/lib \
     -o drv > build.log 2>&1; then
  cat build.log
  fail "compilation of FUNCTION namelist modules failed"
fi

# ---------------------------------------------------------------- valid tables
cat > good.inp <<'EOF'
&FUNCTION
  name = 'kink'
  type = 'tabular'
  tabular_data = 0.0, 0.0,
                 1.0, 1.0,
                 2.0, 10.0,
                 4.0, -2.0
/
&FUNCTION
  name = 'two'
  type = 'tabular'
  tabular_data = 0.0, 1.0,  2.0, 5.0
/
&FUNCTION
  name = 'three'
  type = 'tabular'
  tabular_data(:,1) = -1.0, 2.0
  tabular_data(:,2) =  0.0, 0.0
  tabular_data(:,3) =  5.0, 20.0
/
&FUNCTION
  name = 'dim2'
  type = 'tabular'
  tabular_dim = 2
  tabular_data(:,1) = 0.0, 3.0
  tabular_data(:,2) = 1.0, 4.0
  tabular_data(:,3) = 3.0, 0.0
/
EOF
# 100-point table: x_k = k-1, y_k = (k-1)**2, k=1..100
{
  echo "&FUNCTION"
  echo "  name = 'big'"
  echo "  type = 'tabular'"
  for k in $(seq 1 100); do
    echo "  tabular_data(:,$k) = $((k-1)).0, $(((k-1)*(k-1))).0"
  done
  echo "/"
} >> good.inp

cat > q.txt <<'EOF'
kink 1 -1.0
kink 1 0.5
kink 1 1.5
kink 1 3.0
kink 1 4.0
kink 1 9.0
two 1 1.0
two 1 -3.0
two 1 7.0
three 1 2.5
three 1 6.0
three 1 -0.5
dim2 2 100.0 2.0
dim2 2 -5.0 5.0
big 1 50.5
big 1 98.5
big 1 99.0
big 1 1000.0
EOF

cat > expect.txt <<'EOF'
kink 0.0
kink 0.5
kink 5.5
kink 4.0
kink -2.0
kink -2.0
two 3.0
two 1.0
two 5.0
three 10.0
three 20.0
three 1.0
dim2 2.0
dim2 0.0
big 2550.5
big 9702.5
big 9801.0
big 9801.0
EOF

./drv good.inp q.txt > good.out 2>&1
rc=$?
cat good.out
[[ $rc -eq 0 ]] || fail "valid tabular functions were rejected (exit $rc)"
grep -q '^VERIFY_READ_OK' good.out || fail "reader did not complete"

python3 - good.out expect.txt <<'EOF' || fail "evaluated values do not match expected piecewise-linear interpolation"
import sys
got = [l.split()[1:] for l in open(sys.argv[1]) if l.startswith('VERIFY_EVAL')]
exp = [l.split() for l in open(sys.argv[2]) if l.strip()]
ok = len(got) == len(exp)
if not ok: print("count mismatch", len(got), len(exp))
for g, e in zip(got, exp):
    gv, ev = float(g[1]), float(e[1])
    good = g[0] == e[0] and abs(gv - ev) <= 1e-10 * max(1.0, abs(ev))
    print(("ok  " if good else "BAD ") + f"{e[0]}: got {gv!r} expected {ev!r}")
    ok = ok and good
sys.exit(0 if ok else 1)
EOF

# ---------------------------------------------------------- invalid tables
expect_fatal() {
  local tag=$1
  ./drv "$tag.inp" "" > "$tag.out" 2>&1
  local rc=$?
  cat "$tag.out"
  if [[ $rc -eq 0 ]] || grep -q '^VERIFY_READ_OK' "$tag.out"; then
    fail "invalid table '$tag' was accepted"
  fi
  grep -q '^VERIFY_FATAL' "$tag.out" || fail "invalid table '$tag' did not produce a fatal input error"
}

# hole: point 3 unassigned, point 4 assigned
cat > hole.inp <<'EOF'
&FUNCTION
  name = 'hole'
  type = 'tabular'
  tabular_data(:,1) = 0.0, 0.0
  tabular_data(:,2) = 1.0, 1.0
  tabular_data(:,4) = 3.0, 3.0
/
EOF
expect_fatal hole

# half-assigned point: y of point 3 missing
cat > half.inp <<'EOF'
&FUNCTION
  name = 'half'
  type = 'tabular'
  tabular_data(:,1) = 0.0, 0.0
  tabular_data(:,2) = 1.0, 1.0
  tabular_data(1,3) = 2.0
/
EOF
expect_fatal half

# not ordered: third abscissa not increasing
cat > order.inp <<'EOF'
&FUNCTION
  name = 'order'
  type = 'tabular'
  tabular_data = 0.0, 0.0,  1.0, 1.0,  0.5, 2.0
/
EOF
expect_fatal order

# first points unassigned, later ones assigned
cat > late.inp <<'EOF'
&FUNCTION
  name = 'late'
  type = 'tabular'
  tabular_data(:,3) = 0.0, 0.0
  tabular_data(:,4) = 1.0, 1.0
/
EOF
expect_fatal late

# no data at all
cat > none.inp <<'EOF'
&FUNCTION
  name = 'none'
  type = 'tabular'
/
EOF
expect_fatal none

echo PASS
