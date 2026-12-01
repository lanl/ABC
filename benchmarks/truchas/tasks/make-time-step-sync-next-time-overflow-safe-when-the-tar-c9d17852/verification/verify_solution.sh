#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

MOD="$SRC/src/truchas/drivers/time_step_sync_type.F90"
[[ -f $MOD ]] || fail "missing $MOD"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran

cd "$SCRATCH"

cat > f90_assert.fpp <<'X'
#ifdef NDEBUG
# define ASSERT(x) !! assert( x )
#else
# define ASSERT(x) if(.not.(x)) call f90_assert(__FILE__,__LINE__)
#endif
#define INSIST(x) if(.not.(x)) call f90_assert(__FILE__,__LINE__)
X

cat > kinds.F90 <<'X'
module kinds
  use,intrinsic :: iso_fortran_env, only: i4 => int32, i8 => int64, r4 => real32, r8 => real64
  public
end module kinds
X

cat > f90_assert_stub.F90 <<'X'
subroutine f90_assert (file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'ASSERTION FAILED ', file, ':', line
  error stop 3
end subroutine
X

cat > ref.F90 <<'X'
module ref_tss
  use kinds, only: r8
  implicit none
  private
  public :: ref_next_time, ref_ok
  logical :: ref_ok = .true.
contains
  function ref_next_time (n, tstar, t0, h0, h1) result (t1)
    integer, intent(in) :: n
    real(r8), intent(in) :: tstar, t0, h0, h1
    real(r8) :: t1
    integer :: n0, n1
    real(r8) :: a0, a1, r
    ref_ok = .true.
    a0 = min((tstar - t0)/h0, n + 1.0_r8)
    n0 = ceiling(a0)
    a1 = min((tstar - t0)/h1, n + 1.0_r8)
    n1 = ceiling(a1)
    if (n0 <= n) then
      r = braking_ratio(n0,a0)
      if (h0*r <= h1) then
        t1 = merge(tstar, t0 + h0*r, n0==1)
      else if (n1 <= n) then
        r = braking_ratio(n1,a1)
        t1 = merge(tstar, t0 + h1*r, n1==1)
      else
        t1 = t0 + h1
      end if
    else if (n1 <= n) then
      r = braking_ratio(n1,a1)
      t1 = merge(tstar, t0 + h1*r, n1==1)
    else
      t1 = t0 + h1
    end if
  end function
  function braking_ratio (n, a) result (r)
    integer, intent(in) :: n
    real(r8), intent(in) :: a
    real(r8) :: r, f, s
    integer :: k, it
    select case (n)
    case (1)
      r = a
    case (2)
      r = (sqrt(1 + 4*a) - 1) / 2
    case (3:)
      r = 1 + 2*(a-n)/(n*(n+1))
      do it = 1, 200
        if (it == 200) ref_ok = .false.
        f = r
        do k = 2, n
          f = r*(1 + f)
        end do
        if (abs(f-a) <= 2*spacing(f)) exit
        s = n
        do k = n-1, 1, -1
          s = k + r*s
        end do
        r = r + (a-f)/s
      end do
    end select
  end function
end module ref_tss
X

# Driver: argument selects test group (1 = in-range regression, 2 = far target)
cat > driver.F90 <<'X'
program driver
  use kinds, only: r8
  use time_step_sync_type
  use ref_tss
  implicit none
  character(len=16) :: arg
  integer :: group, nfail, ncase
  call get_command_argument(1, arg)
  read(arg,*) group
  nfail = 0; ncase = 0
  select case (group)
  case (1); call in_range
  case (2); call far_simple
  case (3); call far_mixed
  case (4); call sequence
  end select
  write(*,'(a,i0,a,i0,a,i0)') 'group ', group, ': cases=', ncase, ' failures=', nfail
  if (nfail > 0) error stop 1
contains
  subroutine check(n, tstar, t0, h0, h1, expect)
    integer, intent(in) :: n
    real(r8), intent(in) :: tstar, t0, h0, h1, expect
    type(time_step_sync) :: ts
    real(r8) :: t1
    ts = time_step_sync(n)
    t1 = ts%next_time(tstar, t0, h0, h1)
    ncase = ncase + 1
    if (.not.(t1 == expect)) then
      nfail = nfail + 1
      if (nfail <= 20) write(*,'(a,i0,5(1x,es24.16e3),a,es24.16e3)') 'MISMATCH n=', n, &
          tstar, t0, h0, h1, expect, ' got ', t1
    end if
  end subroutine
  subroutine check_ref(n, tstar, t0, h0, h1)
    integer, intent(in) :: n
    real(r8), intent(in) :: tstar, t0, h0, h1
    real(r8) :: e
    e = ref_next_time(n, tstar, t0, h0, h1)
    if (ref_ok) call check(n, tstar, t0, h0, h1, e)
  end subroutine
  subroutine in_range
    integer :: n, i, j, k
    real(r8) :: t0, tstar, h0, h1, d
    real(r8), parameter :: t0s(3) = [0.0_r8, 1.0_r8, 123.456_r8]
    real(r8), parameter :: fr(13) = [0.05_r8, 0.3_r8, 0.5_r8, 0.77_r8, 0.99_r8, 1.0_r8, &
        1.01_r8, 1.5_r8, 2.0_r8, 2.6_r8, 3.3_r8, 4.0_r8, 6.5_r8]
    do n = 1, 10
      do i = 1, size(t0s)
        t0 = t0s(i)
        d = 0.37_r8 * (1 + i)
        tstar = t0 + d
        do j = 1, size(fr)
          do k = 1, size(fr)
            h0 = d / (fr(j) * n) * 1.0_r8
            h1 = h0 * fr(k)
            call check_ref(n, tstar, t0, h0, h1)
            h0 = d / (n - 1 + 1.0e-3_r8 * j)
            h1 = d / (n - 1 + 1.0e-3_r8 * k + 0.5_r8*(k/7))
            call check_ref(n, tstar, t0, h0, h1)
          end do
        end do
      end do
    end do
  end subroutine
  subroutine far_simple
    integer :: n, i, j
    real(r8) :: t0, tstar, h0, h1
    real(r8), parameter :: hs(6) = [1.0e-12_r8, 1.0e-15_r8, 2.0e-15_r8, 1.0e-17_r8, 1.0e-20_r8, 3.7e-30_r8]
    real(r8), parameter :: ds(4) = [1.0_r8, 10.0_r8, 1.0e5_r8, 1.0e150_r8]
    do n = 1, 8
      do i = 1, size(hs)
        do j = 1, size(ds)
          t0 = 0.0_r8; tstar = t0 + ds(j)
          h0 = hs(i); h1 = 2*hs(i)
          call check(n, tstar, t0, h0, h1, t0 + h1)
          h1 = 0.5_r8*hs(i)
          call check(n, tstar, t0, h0, h1, t0 + h1)
          h1 = hs(i)
          call check(n, tstar, t0, h0, h1, t0 + h1)
          t0 = 1.0_r8; tstar = t0 + ds(j)
          call check(n, tstar, t0, h0, h1, t0 + h1)
        end do
      end do
    end do
  end subroutine
  subroutine far_mixed
    integer :: n
    real(r8) :: t0, tstar, h0, h1
    do n = 2, 8
      t0 = 0.0_r8; tstar = 1.0_r8
      ! last step tiny, proposed step brings target within range
      h0 = 1.0e-15_r8; h1 = 0.3_r8
      call check_ref(n, tstar, t0, h0, h1)
      h0 = 1.0e-20_r8; h1 = 1.0_r8/(n - 0.5_r8)
      call check_ref(n, tstar, t0, h0, h1)
      h0 = 1.0e-18_r8; h1 = 2.0_r8
      call check(n, tstar, t0, h0, h1, tstar)
      ! last step brings target within range, proposed step tiny
      h0 = 0.3_r8; h1 = 1.0e-15_r8
      call check(n, tstar, t0, h0, h1, t0 + h1)
      h0 = 1.0_r8/(n - 0.5_r8); h1 = 1.0e-20_r8
      call check(n, tstar, t0, h0, h1, t0 + h1)
    end do
  end subroutine
  subroutine sequence
    ! march from tiny steps toward target; must land exactly on tstar
    type(time_step_sync) :: ts
    real(r8) :: t0, t1, h, tstar, hprop
    integer :: k, n
    do n = 3, 6
      ts = time_step_sync(n)
      t0 = 0.0_r8; tstar = 1.0_r8; h = 1.0e-16_r8
      do k = 1, 10000
        hprop = min(2*h, 0.1_r8)
        t1 = ts%next_time(tstar, t0, h, hprop)
        ncase = ncase + 1
        if (.not.(t1 > t0) .or. t1 > tstar .or. (t1 - t0) > hprop*(1+1.0e-12_r8)) then
          nfail = nfail + 1
          write(*,*) 'BAD STEP n=', n, ' k=', k, t0, t1, hprop
          return
        end if
        h = t1 - t0; t0 = t1
        if (t1 == tstar) exit
      end do
      if (t0 /= tstar) then
        nfail = nfail + 1; write(*,*) 'did not reach tstar exactly, n=', n, t0
      end if
    end do
  end subroutine
end program
X

status=0
for opt in -O0 -O2; do
  d="$SCRATCH/build$opt"; mkdir -p "$d"; cd "$d"
  if ! $FC $opt -ffree-line-length-none -cpp -I"$SCRATCH" -c "$SCRATCH/kinds.F90" "$SCRATCH/f90_assert_stub.F90" >log 2>&1; then
    cat log; fail "support compile failed"
  fi
  if ! $FC $opt -ffree-line-length-none -cpp -I"$SCRATCH" -I"$SRC/src/truchas/utilities" -c "$MOD" >log 2>&1; then
    cat log; fail "time_step_sync_type.F90 failed to compile ($opt)"
  fi
  $FC $opt -cpp -I"$SCRATCH" -c "$SCRATCH/ref.F90" "$SCRATCH/driver.F90" >log 2>&1 || { cat log; fail "driver compile failed"; }
  $FC $opt -o driver driver.o ref.o time_step_sync_type.o kinds.o f90_assert_stub.o >log 2>&1 || { cat log; fail "link failed"; }
  for g in 1 2 3 4; do
    if timeout 30 ./driver $g; then :; else echo "group $g failed ($opt), rc=$?"; status=1; fi
  done
done

[[ $status -eq 0 ]] || fail "checks failed"
echo PASS
