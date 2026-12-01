#!/bin/bash
# Hidden verifier: linear extrapolation option for Truchas tabular scalar functions.
# The 2016-era tree cannot be configured with the image's CMake helper (no
# config/linux-gcc.cmake), so the functions modules are compiled standalone with
# gfortran together with small stubs for the MPI/logging layers.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

T="$SRC/src/truchas"
[[ -d $T/functions ]] || T="$SRC/truchas/src/truchas"
[[ -d $T/functions ]] || fail "cannot locate src/truchas/functions under $SRC"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
TPLMOD=/opt/truchas-tpl/lib
FFLAGS=(-cpp -ffree-line-length-none -O0 -g -fno-range-check -I"$T/utilities" -I"$TPLMOD" -J"$SCRATCH/mod" -I"$SCRATCH/mod")
mkdir -p "$SCRATCH/mod" "$SCRATCH/obj"
cd "$SCRATCH"

cat > stubs.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  public :: broadcast, global_any, global_all, global_sum
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1, delta_IOP = 1
  logical, public, save :: is_IOP = .true.
  interface broadcast
    module procedure bcast_any
  end interface
contains
  subroutine bcast_any (x)
    type(*), intent(inout) :: x(..)
  end subroutine
  logical function global_any (x)
    logical, intent(in) :: x(..)
    select rank (x)
    rank (0); global_any = x
    rank (1); global_any = any(x)
    rank default; global_any = .false.
    end select
  end function
  logical function global_all (x)
    logical, intent(in) :: x(..)
    select rank (x)
    rank (0); global_all = x
    rank (1); global_all = all(x)
    rank default; global_all = .true.
    end select
  end function
  integer function global_sum (x)
    integer, intent(in) :: x
    global_sum = x
  end function
end module parallel_communication

module truchas_logging_services
  implicit none
  private
  public :: TLS_initialize, TLS_finalize, TLS_set_verbosity, TLS_logging_unit
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP
  public :: TLS_panic, TLS_debug
  type, public :: verb_level
    integer :: level
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  type(verb_level), save, public :: TLS_verbosity = TLS_VERB_NORMAL
  integer, public, save :: TLS_warn_count = 0
  character(len=8192), public, save :: TLS_warn_log = ''
  interface TLS_info
    module procedure info_s, info_a, info_adv
  end interface
  interface TLS_warn
    module procedure warn_s, warn_a
  end interface
  interface TLS_error
    module procedure err_s, err_a
  end interface
contains
  subroutine TLS_initialize
  end subroutine
  subroutine TLS_finalize
  end subroutine
  subroutine TLS_set_verbosity (verbosity)
    type(verb_level), intent(in) :: verbosity
  end subroutine
  integer function TLS_logging_unit ()
    TLS_logging_unit = 6
  end function
  subroutine info_s (message, verbosity)
    character(*), intent(in) :: message
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') 'INFO: '//trim(message)
  end subroutine
  subroutine info_a (message, verbosity)
    character(*), intent(in) :: message(:)
    type(verb_level), intent(in), optional :: verbosity
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'INFO: '//trim(message(j))
    end do
  end subroutine
  subroutine info_adv (message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') 'INFO: '//trim(message)
  end subroutine
  subroutine warn_s (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'WARNING: '//trim(message)
    TLS_warn_count = TLS_warn_count + 1
    TLS_warn_log = trim(TLS_warn_log)//' | '//trim(message)
  end subroutine
  subroutine warn_a (message)
    character(*), intent(in) :: message(:)
    integer :: j
    do j = 1, size(message)
      call warn_s(message(j))
    end do
  end subroutine
  subroutine err_s (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'ERROR: '//trim(message)
  end subroutine
  subroutine err_a (message)
    character(*), intent(in) :: message(:)
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'ERROR: '//trim(message(j))
    end do
  end subroutine
  subroutine TLS_fatal (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'FATAL: '//trim(message)
    error stop 3
  end subroutine
  subroutine TLS_fatal_if_any (errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_fatal_if_IOP (errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_exit
    stop
  end subroutine
  subroutine TLS_panic (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'PANIC: '//trim(message)
    error stop 4
  end subroutine
  subroutine TLS_debug (message)
    character(*), intent(in) :: message
  end subroutine
end module truchas_logging_services

subroutine f90_assert (file, line)
  use truchas_logging_services
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  character(len=512) :: string
  write(string,'(a,i0)') 'Assertion failed at '//file//':', line
  call TLS_panic(trim(string))
end subroutine f90_assert
EOF

# ---------------------------------------------------------------- unit test
cat > test_api.F90 <<'EOF'
program test_api
  use kinds, only: r8
  use scalar_func_class
  use scalar_func_factories
  use scalar_func_tools
  use tabular_scalar_func_type
  implicit none
  real(r8), parameter :: x(5) = [0.0_r8, 1.0_r8, 3.0_r8, 4.0_r8, 6.0_r8]
  real(r8), parameter :: y(5) = [1.0_r8, 3.0_r8, 2.0_r8, 5.0_r8, 4.0_r8]
  class(scalar_func), allocatable :: f, g
  class(scalar_func), pointer :: p
  type(tabular_scalar_func) :: tf
  integer :: nfail, stat
  character(:), allocatable :: errmsg
  real(r8) :: s1, sn, m2, m3, mn, mn1, t1, tn

  nfail = 0
  s1 = (y(2)-y(1))/(x(2)-x(1))
  sn = (y(5)-y(4))/(x(5)-x(4))
  m2 = s1; m3 = (y(3)-y(2))/(x(3)-x(2))
  mn = sn; mn1 = (y(4)-y(3))/(x(4)-x(3))
  t1 = (3*m2 - m3)/2   ! Akima end-node tangents for this data
  tn = (3*mn - mn1)/2

  !! default (nearest)
  call alloc_tabular_scalar_func (f, x, y)
  call chk('default below', f%eval([-2.0_r8]), 1.0_r8)
  call chk('default above', f%eval([9.0_r8]), 4.0_r8)
  call chk('default interior', f%eval([2.0_r8]), 2.5_r8)

  !! explicit nearest
  call alloc_tabular_scalar_func (f, x, y, extrap='nearest')
  call chk('nearest below', f%eval([-2.0_r8]), 1.0_r8)
  call chk('nearest above', f%eval([9.0_r8]), 4.0_r8)

  !! linear, non-smooth, via alloc_
  call alloc_tabular_scalar_func (f, x, y, extrap='linear')
  call chk('linear below', f%eval([-2.0_r8]), y(1)+s1*(-2.0_r8-x(1)))
  call chk('linear below near', f%eval([-0.25_r8]), y(1)+s1*(-0.25_r8-x(1)))
  call chk('linear above', f%eval([9.0_r8]), y(5)+sn*(9.0_r8-x(5)))
  call chk('linear at x1', f%eval([0.0_r8]), 1.0_r8)
  call chk('linear at xn', f%eval([6.0_r8]), 4.0_r8)
  call chk('linear interior', f%eval([2.0_r8]), 2.5_r8)
  call chk('linear interior2', f%eval([5.0_r8]), 4.5_r8)

  !! linear via new_ pointer factory
  p => new_tabular_scalar_func(x, y, extrap='linear')
  call chk('new_ linear below', p%eval([-3.0_r8]), y(1)+s1*(-3.0_r8-x(1)))
  call chk('new_ linear above', p%eval([7.5_r8]), y(5)+sn*(7.5_r8-x(5)))
  deallocate(p)
  p => new_tabular_scalar_func(x, y)
  call chk('new_ default above', p%eval([7.5_r8]), 4.0_r8)
  deallocate(p)

  !! constructor directly, with dim
  tf = tabular_scalar_func(x, y, dim=2, extrap='linear')
  call chk('ctor dim=2 below', tf%eval([100.0_r8, -2.0_r8]), y(1)+s1*(-2.0_r8-x(1)))
  call chk('ctor dim=2 above', tf%eval([-100.0_r8, 9.0_r8]), y(5)+sn*(9.0_r8-x(5)))

  !! linear, smooth (Akima): slope is the end-node Akima tangent
  call alloc_tabular_scalar_func (f, x, y, smooth=.true., extrap='linear')
  call chk('akima linear below', f%eval([-2.0_r8]), y(1)+t1*(-2.0_r8-x(1)))
  call chk('akima linear above', f%eval([9.0_r8]), y(5)+tn*(9.0_r8-x(5)))
  call chk('akima linear at x1', f%eval([0.0_r8]), 1.0_r8)
  call alloc_tabular_scalar_func (f, x, y, smooth=.true.)
  call chk('akima default below', f%eval([-2.0_r8]), 1.0_r8)
  call chk('akima default above', f%eval([9.0_r8]), 4.0_r8)
  p => new_tabular_scalar_func(x, y, smooth=.true., extrap='linear')
  call chk('new_ akima linear above', p%eval([8.0_r8]), y(5)+tn*(8.0_r8-x(5)))
  deallocate(p)
  !! two-point smooth table
  call alloc_tabular_scalar_func (f, [1.0_r8,3.0_r8], [2.0_r8,6.0_r8], smooth=.true., extrap='linear')
  call chk('akima 2pt below', f%eval([0.0_r8]), 0.0_r8)
  call chk('akima 2pt above', f%eval([4.0_r8]), 8.0_r8)

  !! antiderivatives, x0 inside range: G(2) = 10
  call alloc_tabular_scalar_func (f, x, y, extrap='linear')
  call alloc_scalar_func_antideriv (f, 2.0_r8, 10.0_r8, g, stat, errmsg)
  if (stat /= 0) then
    print *, 'FAILED: antideriv stat /= 0'; nfail = nfail + 1
  else
    call chk('ad linear x0', g%eval([2.0_r8]), 10.0_r8)
    call chk('ad linear interior', g%eval([5.0_r8]), 20.5_r8)
    call chk('ad linear below', g%eval([-2.0_r8]), 7.25_r8)
    call chk('ad linear above', g%eval([9.0_r8]), 34.5_r8)
    call chk('ad linear x1', g%eval([0.0_r8]), 5.25_r8)
  end if
  call alloc_tabular_scalar_func (f, x, y)
  call alloc_scalar_func_antideriv (f, 2.0_r8, 10.0_r8, g, stat, errmsg)
  if (stat /= 0) then
    print *, 'FAILED: antideriv stat /= 0'; nfail = nfail + 1
  else
    call chk('ad nearest below', g%eval([-2.0_r8]), 3.25_r8)
    call chk('ad nearest above', g%eval([9.0_r8]), 36.75_r8)
  end if
  !! antiderivative normalised at a point outside the table: G(-1) = 0
  call alloc_tabular_scalar_func (f, x, y, extrap='linear')
  call alloc_scalar_func_antideriv (f, -1.0_r8, 0.0_r8, g, stat, errmsg)
  if (stat /= 0) then
    print *, 'FAILED: antideriv stat /= 0'; nfail = nfail + 1
  else
    call chk('ad linear x0 outside', g%eval([-1.0_r8]), 0.0_r8)
    call chk('ad linear (out) below', g%eval([-2.0_r8]), 2.0_r8)
    call chk('ad linear (out) above', g%eval([9.0_r8]), 29.25_r8)
    call chk('ad linear (out) interior', g%eval([5.0_r8]), 15.25_r8)
  end if
  call alloc_tabular_scalar_func (f, x, y, extrap='nearest')
  call alloc_scalar_func_antideriv (f, -1.0_r8, 0.0_r8, g, stat, errmsg)
  if (stat /= 0) then
    print *, 'FAILED: antideriv stat /= 0'; nfail = nfail + 1
  else
    call chk('ad nearest (out) above', g%eval([9.0_r8]), 32.5_r8)
    call chk('ad nearest (out) below', g%eval([-2.0_r8]), -1.0_r8)
  end if

  if (nfail > 0) then
    print '(a,i0)', 'API_TEST_FAILURES=', nfail
    stop 1
  end if
  print '(a)', 'API_TEST_OK'

contains

  subroutine chk (label, val, expect)
    character(*), intent(in) :: label
    real(r8), intent(in) :: val, expect
    if (abs(val-expect) > 1.0e-10_r8*max(1.0_r8,abs(expect))) then
      print '(3a,2es24.15)', 'FAILED: ', label, ' got/expected', val, expect
      nfail = nfail + 1
    end if
  end subroutine

end program test_api
EOF

cat > test_badextrap.F90 <<'EOF'
program test_badextrap
  use kinds, only: r8
  use scalar_func_class
  use scalar_func_factories
  implicit none
  class(scalar_func), allocatable :: f
  call alloc_tabular_scalar_func (f, [0.0_r8,1.0_r8], [0.0_r8,1.0_r8], extrap='cubic')
  print '(a)', 'BAD_EXTRAP_ACCEPTED'
end program
EOF

# ---------------------------------------------------------------- namelist test
cat > test_nml.F90 <<'EOF'
program test_nml
  use kinds, only: r8
  use scalar_func_class
  use function_namelist
  use truchas_logging_services, only: TLS_warn_log
  implicit none
  class(scalar_func), allocatable :: f
  character(256) :: file
  integer :: lun, nfail
  logical :: expect_warn
  character(8) :: arg2
  nfail = 0
  call get_command_argument(1, file)
  call get_command_argument(2, arg2)
  expect_warn = (arg2 == 'warn')
  open(newunit=lun, file=trim(file), action='read', status='old')
  call read_function_namelists (lun)
  close(lun)
  print '(a)', 'NML_READ_DONE'
  if (arg2 == 'bad') stop 0

  call lookup_func ('f-default', f)
  call need(allocated(f), 'f-default missing')
  if (allocated(f)) then
    call chk('nml default below', f%eval([-2.0_r8]), 1.0_r8)
    call chk('nml default above', f%eval([9.0_r8]), 4.0_r8)
  end if
  call lookup_func ('f-nearest', f)
  call need(allocated(f), 'f-nearest missing')
  if (allocated(f)) then
    call chk('nml nearest below', f%eval([-2.0_r8]), 1.0_r8)
    call chk('nml nearest above', f%eval([9.0_r8]), 4.0_r8)
  end if
  call lookup_func ('f-linear', f)
  call need(allocated(f), 'f-linear missing')
  if (allocated(f)) then
    call chk('nml linear below', f%eval([-2.0_r8]), -3.0_r8)
    call chk('nml linear above', f%eval([9.0_r8]), 2.5_r8)
    call chk('nml linear interior', f%eval([2.0_r8]), 2.5_r8)
  end if
  call lookup_func ('f-linear-uc', f)
  call need(allocated(f), 'f-linear-uc missing')
  if (allocated(f)) then
    call chk('nml LINEAR below', f%eval([-1.0_r8]), -1.0_r8)
    call chk('nml LINEAR above', f%eval([8.0_r8]), 8.0_r8)
  end if
  call lookup_func ('f-akima', f)
  call need(allocated(f), 'f-akima missing')
  if (allocated(f)) then
    call chk('nml akima linear below', f%eval([-2.0_r8]), 1.0_r8 + 3.25_r8*(-2.0_r8))
    call chk('nml akima linear above', f%eval([9.0_r8]), 4.0_r8 - 2.25_r8*3.0_r8)
  end if
  call lookup_func ('p-const', f)
  call need(allocated(f), 'p-const missing')
  if (allocated(f)) call chk('nml poly', f%eval([5.0_r8]), 7.0_r8)
  if (expect_warn) then
    call need(index(upper(TLS_warn_log), 'TABULAR_EXTRAP') > 0, &
        'no warning mentioning TABULAR_EXTRAP for non-tabular function')
  end if

  if (nfail > 0) then
    print '(a,i0)', 'NML_TEST_FAILURES=', nfail
    stop 1
  end if
  print '(a)', 'NML_TEST_OK'

contains

  function upper (s) result (u)
    character(*), intent(in) :: s
    character(len(s)) :: u
    integer :: i
    u = s
    do i = 1, len(s)
      if (iachar(s(i:i)) >= iachar('a') .and. iachar(s(i:i)) <= iachar('z')) &
          u(i:i) = achar(iachar(s(i:i)) - 32)
    end do
  end function

  subroutine need (ok, msg)
    logical, intent(in) :: ok
    character(*), intent(in) :: msg
    if (.not.ok) then
      print '(2a)', 'FAILED: ', msg
      nfail = nfail + 1
    end if
  end subroutine

  subroutine chk (label, val, expect)
    character(*), intent(in) :: label
    real(r8), intent(in) :: val, expect
    if (abs(val-expect) > 1.0e-10_r8*max(1.0_r8,abs(expect))) then
      print '(3a,2es24.15)', 'FAILED: ', label, ' got/expected', val, expect
      nfail = nfail + 1
    end if
  end subroutine

end program test_nml
EOF

TAB="TABULAR_DATA = 0.0, 1.0,  1.0, 3.0,  3.0, 2.0,  4.0, 5.0,  6.0, 4.0"
cat > good.inp <<EOF
&FUNCTION
  NAME = 'f-default'
  TYPE = 'tabular'
  $TAB
/
&FUNCTION
  NAME = 'f-nearest'
  TYPE = 'tabular'
  $TAB
  TABULAR_EXTRAP = 'nearest'
/
&FUNCTION
  NAME = 'f-linear'
  TYPE = 'tabular'
  $TAB
  TABULAR_EXTRAP = 'Linear'
/
&FUNCTION
  NAME = 'f-linear-uc'
  TYPE = 'TABULAR'
  TABULAR_DATA = 0.0, 0.0,  2.0, 2.0
  TABULAR_EXTRAP = 'LINEAR'
  TABULAR_INTERP = 'linear'
/
&FUNCTION
  NAME = 'f-akima'
  TYPE = 'tabular'
  $TAB
  TABULAR_INTERP = 'akima'
  TABULAR_EXTRAP = 'LINEAR'
/
&FUNCTION
  NAME = 'p-const'
  TYPE = 'polynomial'
  POLY_COEFFICIENTS = 7.0
  POLY_EXPONENTS = 0
  TABULAR_EXTRAP = 'linear'
/
EOF

cat > bad.inp <<EOF
&FUNCTION
  NAME = 'f-bad'
  TYPE = 'tabular'
  $TAB
  TABULAR_EXTRAP = 'bogus'
/
EOF

# ---------------------------------------------------------------- compile
LIBSRC=(
  "$T/utilities/kinds.F90"
  "$SCRATCH/stubs.F90"
  "$T/utilities/string_utilities.F90"
  "$T/utilities/input_utilities.F90"
  "$T/functions/scalar_func_class.F90"
  "$T/functions/const_scalar_func_type.F90"
  "$T/functions/poly_scalar_func_type.F90"
  "$T/functions/mpoly_scalar_func_type.F90"
  "$T/functions/fptr_scalar_func_type.F90"
  "$T/functions/tabular_scalar_func_type.F90"
  "$T/functions/scalar_func_factories.F90"
  "$T/functions/scalar_func_tools.F90"
  "$T/functions/scalar_func_map_type.F90"
  "$T/functions/function_namelist.F90"
)
OBJS=()
i=0
for s in "${LIBSRC[@]}"; do
  [[ -f $s ]] || fail "missing source $s"
  i=$((i+1))
  o="$SCRATCH/obj/$i.o"
  $FC "${FFLAGS[@]}" -c "$s" -o "$o" > "compile_$i.log" 2>&1 || { tail -n 40 "compile_$i.log"; fail "compile failed: $s"; }
  OBJS+=("$o")
done

build_prog() {
  $FC "${FFLAGS[@]}" "$1.F90" "${OBJS[@]}" -L"$TPLMOD" -Wl,-rpath,"$TPLMOD" -lpetaca -o "$1" > "$1.build.log" 2>&1
}

status_ok=1

# 1. API unit test
if build_prog test_api; then
  if ./test_api > api.out 2>&1 && grep -q '^API_TEST_OK' api.out; then
    echo "verify: API test ok"
  else
    cat api.out; echo "verify: API test failed"; status_ok=0
  fi
else
  tail -n 40 test_api.build.log; echo "verify: API test did not compile"; status_ok=0
fi

# 2. invalid extrap value to the factory must abort
if build_prog test_badextrap; then
  if ./test_badextrap > bad_api.out 2>&1; then
    cat bad_api.out; echo "verify: invalid extrap accepted by factory"; status_ok=0
  elif grep -q BAD_EXTRAP_ACCEPTED bad_api.out; then
    cat bad_api.out; echo "verify: invalid extrap accepted by factory"; status_ok=0
  else
    echo "verify: invalid extrap rejected ok"
  fi
else
  tail -n 40 test_badextrap.build.log; echo "verify: bad-extrap test did not compile"; status_ok=0
fi

# 3. namelist
if build_prog test_nml; then
  if ./test_nml good.inp warn > nml.out 2>&1 && grep -q '^NML_TEST_OK' nml.out; then
    echo "verify: namelist test ok"
  else
    cat nml.out; echo "verify: namelist test failed"; status_ok=0
  fi
  if ./test_nml bad.inp bad > nmlbad.out 2>&1; then
    cat nmlbad.out; echo "verify: bogus TABULAR_EXTRAP not rejected"; status_ok=0
  elif grep -q NML_READ_DONE nmlbad.out; then
    cat nmlbad.out; echo "verify: bogus TABULAR_EXTRAP not rejected"; status_ok=0
  else
    echo "verify: bogus TABULAR_EXTRAP rejected ok"
  fi
else
  tail -n 40 test_nml.build.log; echo "verify: namelist test did not compile"; status_ok=0
fi

[[ $status_ok == 1 ]] || fail "one or more checks failed"
echo PASS
exit 0
