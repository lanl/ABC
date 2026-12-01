#!/bin/bash
# Hidden verifier: Truchas time_step_sync braking-ratio infinite loop (issue #296).
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no Fortran compiler"

MOD="$(grep -rlis --include='*.F90' --include='*.f90' -E '^[[:space:]]*module[[:space:]]+time_step_sync_type([[:space:]]|$)' "$SRC/src" | head -n1)"
[[ -n "$MOD" ]] || fail "module time_step_sync_type not found"
KINDS="$SRC/src/truchas/utilities/kinds.F90"
[[ -f "$KINDS" ]] || KINDS="$(grep -rlis --include='*.F90' -E '^[[:space:]]*module[[:space:]]+kinds([[:space:]]|$)' "$SRC/src" | head -n1)"
[[ -f "$KINDS" ]] || fail "kinds module not found"
ASSERTDIR="$(dirname "$(find "$SRC/src/truchas/utilities" -name f90_assert.fpp | head -n1)")"

cat > "$SCRATCH/check.F90" <<'FEOF'
program check_tss
  use kinds, only: r8
  use time_step_sync_type
  implicit none
  integer, parameter :: q = selected_real_kind(30)
  integer, parameter :: TOL_ULPS = 8
  type(time_step_sync) :: ts
  integer :: n, i, nmax, nbad, nland, step
  integer(8) :: seed
  real(r8) :: a, t1, r, rx, err, maxerr, tstar, t, h, hprop, scale
  character(len=16) :: arg

  call get_command_argument(1, arg)
  select case (trim(arg))
  case ('single')
    ts = time_step_sync(5)
    t1 = ts%next_time(4.502127907278313_r8, 0.0_r8, 1.0_r8, 1.0_r8)
    call check_ratio(5, 4.502127907278313_r8, t1, err)
    if (err > TOL_ULPS) then
      print *, 'BAD single', t1, err
      stop 1
    end if
    print *, 'single ok', t1, err
  case ('sweep')
    nbad = 0; maxerr = 0
    seed = 20190420_8
    do i = 1, 300000
      n = 3 + int(mod(next_rand(), 18_8))
      a = (n-1) + (real(mod(next_rand(), 2_8**52), r8) + 1) / 2.0_r8**52
      scale = 2.0_r8**int(mod(next_rand(), 21_8) - 10)
      nmax = n + int(mod(next_rand(), 3_8))
      ts = time_step_sync(nmax)
      t1 = ts%next_time(a*scale, 0.0_r8, scale, scale)
      call check_ratio(n, a, t1/scale, err)
      maxerr = max(maxerr, err)
      if (err > TOL_ULPS) then
        nbad = nbad + 1
        if (nbad <= 10) print *, 'BAD sweep', n, a, t1/scale, err
      end if
    end do
    do n = 3, 20
      do i = 0, 200
        if (i == 0) then
          a = n
        else if (i == 1) then
          a = nearest(real(n-1,r8), 1.0_r8)
        else if (i <= 100) then
          a = n - (i-1)*spacing(real(n,r8))
        else
          a = (n-1) + (i-100)*spacing(real(n-1,r8))
        end if
        ts = time_step_sync(n)
        t1 = ts%next_time(a, 0.0_r8, 1.0_r8, 1.0_r8)
        call check_ratio(n, a, t1, err)
        maxerr = max(maxerr, err)
        if (err > TOL_ULPS) then
          nbad = nbad + 1
          if (nbad <= 10) print *, 'BAD edge', n, a, t1, err
        end if
      end do
    end do
    print *, 'sweep maxerr (ulps) =', maxerr, ' nbad =', nbad
    if (nbad > 0) stop 1
  case ('landing')
    nbad = 0
    seed = 4242_8
    do i = 1, 20000
      nmax = 3 + int(mod(next_rand(), 10_8))
      ts = time_step_sync(nmax)
      hprop = 0.5_r8 + real(mod(next_rand(), 1000000_8), r8)*1.0e-6_r8
      tstar = 1.0_r8 + real(mod(next_rand(), 10000000_8), r8)*1.0e-5_r8
      t = real(mod(next_rand(), 1000_8), r8)*1.0e-3_r8
      h = hprop
      nland = 0
      do step = 1, 1000000
        t1 = ts%next_time(tstar, t, h, hprop)
        if (.not.(t1 > t) .or. t1 > t + hprop .or. t1 > tstar) then
          nbad = nbad + 1
          if (nbad <= 10) print *, 'BAD step', tstar, t, h, hprop, t1
          exit
        end if
        h = t1 - t
        t = t1
        if (t == tstar) exit
      end do
      if (t /= tstar) then
        nbad = nbad + 1
        if (nbad <= 10) print *, 'BAD landing', tstar, t
      end if
    end do
    print *, 'landing nbad =', nbad
    if (nbad > 0) stop 1
  case default
    stop 2
  end select

contains

  integer(8) function next_rand()
    seed = ieor(seed, ishft(seed, 13))
    seed = ieor(seed, ishft(seed, -7))
    seed = ieor(seed, ishft(seed, 17))
    next_rand = iand(seed, huge(seed))
  end function

  subroutine check_ratio(n, a, rr, err)
    integer, intent(in) :: n
    real(r8), intent(in) :: a, rr
    real(r8), intent(out) :: err
    real(q) :: x, f, s
    integer :: k, it
    x = real(rr, q)
    if (.not.(rr > 0 .and. rr <= 1)) then
      err = huge(1.0_r8)
      return
    end if
    do it = 1, 8
      f = x
      do k = 2, n
        f = x*(1 + f)
      end do
      s = n
      do k = n-1, 1, -1
        s = k + x*s
      end do
      x = x - (f - real(a,q))/s
    end do
    rx = real(x, r8)
    err = abs(real(rr,q) - x) / real(spacing(rx), q)
  end subroutine

end program check_tss
FEOF

cd "$SCRATCH"
"$FC" -O2 -cpp -DNDEBUG -fimplicit-none -ffree-line-length-none -I"$ASSERTDIR" -I"$(dirname "$MOD")" \
    "$KINDS" "$MOD" check.F90 -o check > build.log 2>&1 || { cat build.log; fail "compilation failed"; }

for mode in single sweep landing; do
  echo "--- $mode"
  timeout -s KILL 60 ./check "$mode"
  rc=$?
  if [[ $rc -eq 137 ]]; then fail "$mode: did not terminate (timeout)"; fi
  [[ $rc -eq 0 ]] || fail "$mode: check failed (rc=$rc)"
done

echo PASS
