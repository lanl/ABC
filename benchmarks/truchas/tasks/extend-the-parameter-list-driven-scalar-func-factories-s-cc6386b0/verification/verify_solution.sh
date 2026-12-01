#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
FUN="$SRC/src/truchas/functions"
UTL="$SRC/src/truchas/utilities"
[[ -f $FUN/scalar_func_factories.F90 ]] || fail "scalar_func_factories.F90 not found"
[[ -f $TPL/lib/parameter_list_type.mod ]] || fail "petaca not found in $TPL"

cd "$SCRATCH"

# Stubs for the Truchas assertion handler and logging services so the
# function modules can be compiled stand-alone.
cat > stubs.F90 <<'F'
module truchas_logging_services
  implicit none
  public
contains
  subroutine TLS_fatal(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'TLS_FATAL: ', msg
    error stop 7
  end subroutine
  subroutine TLS_panic(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'TLS_PANIC: ', msg
    error stop 7
  end subroutine
  subroutine TLS_info(msg)
    character(*), intent(in) :: msg
    write(*,'(a)') msg
  end subroutine
  subroutine TLS_warn(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'TLS_WARN: ', msg
  end subroutine
  subroutine TLS_error(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'TLS_ERROR: ', msg
    error stop 7
  end subroutine
end module
subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(3a,i0)') 'ASSERTION FAILED: ', file, ':', line
  error stop 7
end subroutine
F

FFLAGS=(-cpp -DNDEBUG -ffree-line-length-none -fimplicit-none -O0 -I"$UTL" -I"$FUN" -I"$TPL/lib" -I.)
SRCS=(stubs.F90 "$UTL/kinds.F90" "$FUN/scalar_func_class.F90")
for f in const_scalar_func_type fptr_scalar_func_type poly_scalar_func_type \
         mpoly_scalar_func_type tabular_scalar_func_type scalar_func_factories; do
  [[ -f $FUN/$f.F90 ]] || fail "missing $f.F90"
  SRCS+=("$FUN/$f.F90")
done
OBJS=()
for s in "${SRCS[@]}"; do
  o="$(basename "${s%.*}").o"
  "$FC" "${FFLAGS[@]}" -c "$s" -o "$o" > "build_$o.log" 2>&1 || { cat "build_$o.log"; fail "compile failed: $s"; }
  OBJS+=("$o")
done

cat > drv.F90 <<'F'
module chk
  use kinds, only: r8
  implicit none
  integer :: nfail = 0
contains
  subroutine check(label, got, expect)
    character(*), intent(in) :: label
    real(r8), intent(in) :: got, expect
    if (abs(got-expect) > 1.0e-12_r8*max(1.0_r8,abs(expect))) then
      nfail = nfail + 1
      write(*,'(a,2es24.15)') 'MISMATCH '//label, got, expect
    end if
  end subroutine
end module

program drv
  use kinds, only: r8
  use chk
  use parameter_list_type
  use scalar_func_factories
  implicit none
  type(parameter_list) :: p
  class(scalar_func), allocatable :: fa
  class(scalar_func), pointer :: fp
  real(r8) :: pts2(2,4), pts3(3,3), pts1(4), x, y, z, u, e
  integer :: k
  character(16) :: mode

  call get_command_argument(1, mode)
  pts2 = reshape([0.5_r8,2.0_r8, -1.5_r8,0.25_r8, 3.0_r8,-2.0_r8, 1.0_r8,-1.0_r8],[2,4])
  pts3 = reshape([0.5_r8,2.0_r8,-1.0_r8, -1.5_r8,0.25_r8,3.0_r8, 2.0_r8,1.0_r8,0.5_r8],[3,3])
  pts1 = [0.0_r8, 0.5_r8, -2.0_r8, 3.25_r8]

  select case (trim(mode))
  case ('alloc2c')  ! 2-var, center given, alloc_scalar_func
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8, 3.0_r8, -0.5_r8])
    call p%set('poly-powers', reshape([2,1, 0,3, 1,0],[2,3]))
    call p%set('poly-center', [1.0_r8, -1.0_r8])
    call alloc_scalar_func(fa, p)
    do k = 1, 4
      x = pts2(1,k); y = pts2(2,k)
      e = 2*(x-1)**2*(y+1) + 3*(y+1)**3 - 0.5_r8*(x-1)
      call check('alloc2c', fa%eval(pts2(:,k)), e)
    end do
  case ('new2c')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8, 3.0_r8, -0.5_r8])
    call p%set('poly-powers', reshape([2,1, 0,3, 1,0],[2,3]))
    call p%set('poly-center', [1.0_r8, -1.0_r8])
    fp => new_scalar_func(p)
    do k = 1, 4
      x = pts2(1,k); y = pts2(2,k)
      e = 2*(x-1)**2*(y+1) + 3*(y+1)**3 - 0.5_r8*(x-1)
      call check('new2c', fp%eval(pts2(:,k)), e)
    end do
  case ('alloc2d')  ! no center -> zero default
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [4.0_r8, 1.5_r8])
    call p%set('poly-powers', reshape([1,2, 3,0],[2,2]))
    call alloc_scalar_func(fa, p)
    do k = 1, 4
      x = pts2(1,k); y = pts2(2,k)
      call check('alloc2d', fa%eval(pts2(:,k)), 4*x*y**2 + 1.5_r8*x**3)
    end do
  case ('new2d')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [4.0_r8, 1.5_r8])
    call p%set('poly-powers', reshape([1,2, 3,0],[2,2]))
    fp => new_scalar_func(p)
    do k = 1, 4
      x = pts2(1,k); y = pts2(2,k)
      call check('new2d', fp%eval(pts2(:,k)), 4*x*y**2 + 1.5_r8*x**3)
    end do
  case ('alloc3c')  ! 3-var, center given
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [1.0_r8, -2.0_r8, 0.75_r8, 5.0_r8])
    call p%set('poly-powers', reshape([1,1,1, 2,0,1, 0,0,0, 0,2,0],[3,4]))
    call p%set('poly-center', [0.5_r8, -0.25_r8, 2.0_r8])
    call alloc_scalar_func(fa, p)
    do k = 1, 3
      x = pts3(1,k)-0.5_r8; y = pts3(2,k)+0.25_r8; z = pts3(3,k)-2.0_r8
      call check('alloc3c', fa%eval(pts3(:,k)), x*y*z - 2*x**2*z + 0.75_r8 + 5*y**2)
    end do
  case ('new3d')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [1.0_r8, -2.0_r8, 0.75_r8])
    call p%set('poly-powers', reshape([1,1,1, 0,0,2, 3,0,0],[3,3]))
    fp => new_scalar_func(p)
    do k = 1, 3
      x = pts3(1,k); y = pts3(2,k); z = pts3(3,k)
      call check('new3d', fp%eval(pts3(:,k)), x*y*z - 2*z**2 + 0.75_r8*x**3)
    end do
  case ('alloc1c')  ! single-variable, vector powers, scalar center
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [1.0_r8, -3.0_r8, 2.0_r8])
    call p%set('poly-powers', [0, 1, 3])
    call p%set('poly-center', 0.5_r8)
    call alloc_scalar_func(fa, p)
    do k = 1, 4
      u = pts1(k) - 0.5_r8
      call check('alloc1c', fa%eval([pts1(k)]), 1 - 3*u + 2*u**3)
    end do
  case ('new1c')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [1.0_r8, -3.0_r8, 2.0_r8])
    call p%set('poly-powers', [0, 1, 3])
    call p%set('poly-center', 0.5_r8)
    fp => new_scalar_func(p)
    do k = 1, 4
      u = pts1(k) - 0.5_r8
      call check('new1c', fp%eval([pts1(k)]), 1 - 3*u + 2*u**3)
    end do
  case ('alloc1d')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8, 0.5_r8])
    call p%set('poly-powers', [2, 1])
    call alloc_scalar_func(fa, p)
    do k = 1, 4
      u = pts1(k)
      call check('alloc1d', fa%eval([u]), 2*u**2 + 0.5_r8*u)
    end do
  case ('new1d')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8, 0.5_r8])
    call p%set('poly-powers', [2, 1])
    fp => new_scalar_func(p)
    do k = 1, 4
      u = pts1(k)
      call check('new1d', fp%eval([u]), 2*u**2 + 0.5_r8*u)
    end do
  case ('const')
    call p%set('type', 'constant')
    call p%set('value', 2.5_r8)
    call alloc_scalar_func(fa, p)
    call check('const', fa%eval([1.0_r8]), 2.5_r8)
  case ('bad_alloc')  ! scalar powers: neither vector nor matrix -> must abort
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8])
    call p%set('poly-powers', 2)
    call alloc_scalar_func(fa, p)
    write(*,'(a)') 'NO-ABORT'
    stop 0
  case ('bad_new')
    call p%set('type', 'polynomial')
    call p%set('poly-coef', [2.0_r8])
    call p%set('poly-powers', 2)
    fp => new_scalar_func(p)
    write(*,'(a)') 'NO-ABORT'
    stop 0
  case default
    error stop 99
  end select
  if (nfail > 0) error stop 5
  write(*,'(a)') 'CASE-OK'
end program
F

"$FC" "${FFLAGS[@]}" drv.F90 "${OBJS[@]}" -L"$TPL/lib" -lpetaca -Wl,-rpath,"$TPL/lib" -o drv > build_drv.log 2>&1 \
  || { cat build_drv.log; fail "driver build failed"; }

bad=0
for c in alloc2c new2c alloc2d new2d alloc3c new3d alloc1c new1c alloc1d new1d const; do
  out="$(timeout 60 ./drv "$c" 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]] && grep -qx 'CASE-OK' <<<"$out"; then
    echo "case $c: ok"
  else
    echo "case $c: FAILED (rc=$rc)"; echo "$out" | head -20; bad=1
  fi
done
for c in bad_alloc bad_new; do
  out="$(timeout 60 ./drv "$c" 2>&1)"; rc=$?
  if [[ $rc -ne 0 ]] && ! grep -q 'NO-ABORT' <<<"$out"; then
    echo "case $c: ok (aborted)"
  else
    echo "case $c: FAILED (did not abort)"; bad=1
  fi
done

[[ $bad -eq 0 ]] || fail "one or more cases failed"
echo PASS
