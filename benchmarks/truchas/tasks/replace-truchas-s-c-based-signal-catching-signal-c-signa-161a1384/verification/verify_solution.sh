#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no Fortran compiler"

T="$SRC/src/truchas"
MOD="$T/utilities/signal_handler.F90"
[[ -f "$MOD" ]] || fail "missing $MOD"

# --- structural requirements stated in the task ---
[[ ! -e "$T/drivers/signal.c" ]] || fail "drivers/signal.c still present"
[[ ! -e "$T/drivers/signal_module.F90" ]] || fail "drivers/signal_module.F90 still present"
if grep -rIiE --include='*.cmake' --include='CMakeLists.txt' 'signal\.c\b|signal_module\.F90' "$SRC/src" >/dev/null 2>&1; then
  fail "build files still reference signal.c or signal_module.F90"
fi
grep -iqE '(^|[[:space:]/])utilities/signal_handler\.F90' "$T/utilities/TruchasFiles.cmake" \
  || fail "utilities/signal_handler.F90 not in utilities source list"

DRV="$T/drivers/drivers.F90"
sed -e 's/!.*$//' "$DRV" | tr 'A-Z' 'a-z' > "$SCRATCH/drv.txt"
grep -qE 'signal_module|signalset|signalinquire' "$SCRATCH/drv.txt" && fail "drivers.F90 still uses old signal interface"
grep -qE '\buse([[:space:]]*,[[:space:]]*non_intrinsic)?([[:space:]]*::[[:space:]]*|[[:space:]]+)signal_handler\b' "$SCRATCH/drv.txt" || fail "drivers.F90 does not use signal_handler"
grep -qE 'init_signal_handler[[:space:]]*\([[:space:]]*([a-z_0-9]+[[:space:]]*=[[:space:]]*)?sigusr2[[:space:]]*\)' "$SCRATCH/drv.txt" || fail "drivers.F90 does not register SIGUSR2"
grep -qE 'read_signal[[:space:]]*\([[:space:]]*([a-z_0-9]+[[:space:]]*=[[:space:]]*)?sigusr2[[:space:]]*,' "$SCRATCH/drv.txt" || fail "drivers.F90 does not poll SIGUSR2"

# --- behavioural unit test of the module, compiled standalone ---
cat > "$SCRATCH/t.F90" <<'FEOF'
program t
  use,intrinsic :: iso_c_binding, only: c_int
  use signal_handler
  implicit none
  interface
    function c_raise(sig) result(r) bind(c,name='raise')
      import c_int
      integer(c_int), value :: sig
      integer(c_int) :: r
    end function
  end interface
  logical :: r
  integer :: nfail = 0
  integer(c_int) :: s, unk

  if (SIGHUP /= 1)  call bad('SIGHUP value')
  if (SIGUSR1 /= 10) call bad('SIGUSR1 value')
  if (SIGUSR2 /= 12) call bad('SIGUSR2 value')
  if (SIGURG /= 23) call bad('SIGURG value')
  if (kind(SIGUSR2) /= c_int) call bad('kind')

  ! nothing received yet
  call read_signal(SIGHUP, r);  if (r) call bad('initial HUP')
  call read_signal(SIGUSR1, r); if (r) call bad('initial USR1')
  call read_signal(SIGUSR2, r); if (r) call bad('initial USR2')
  call read_signal(SIGURG, r);  if (r) call bad('initial URG')
  unk = 15; call read_signal(unk, r); if (r) call bad('unknown 15')
  unk = 99; call read_signal(unk, r); if (r) call bad('unknown 99')
  unk = 0;  call read_signal(unk, r); if (r) call bad('unknown 0')

  call init_signal_handler(SIGUSR2)
  call read_signal(SIGUSR2, r); if (r) call bad('USR2 after init only')
  s = c_raise(SIGUSR2)
  call read_signal(SIGUSR2, r); if (.not.r) call bad('USR2 not received')
  call read_signal(SIGUSR2, r); if (r) call bad('USR2 not cleared')
  ! handler remains installed
  s = c_raise(SIGUSR2)
  s = c_raise(SIGUSR2)
  s = c_raise(SIGUSR2)
  call read_signal(SIGUSR1, r); if (r) call bad('USR1 set by USR2')
  call read_signal(SIGHUP, r);  if (r) call bad('HUP set by USR2')
  call read_signal(SIGURG, r);  if (r) call bad('URG set by USR2')
  call read_signal(SIGUSR2, r); if (.not.r) call bad('USR2 repeat not received')
  call read_signal(SIGUSR2, r); if (r) call bad('USR2 repeat not cleared')

  ! independent flags for the other signals
  call init_signal_handler(SIGHUP)
  call init_signal_handler(SIGUSR1)
  call init_signal_handler(SIGURG)
  s = c_raise(SIGUSR1)
  call read_signal(SIGHUP, r);  if (r) call bad('HUP set by USR1')
  call read_signal(SIGUSR2, r); if (r) call bad('USR2 set by USR1')
  call read_signal(SIGURG, r);  if (r) call bad('URG set by USR1')
  call read_signal(SIGUSR1, r); if (.not.r) call bad('USR1 not received')
  call read_signal(SIGUSR1, r); if (r) call bad('USR1 not cleared')
  s = c_raise(SIGHUP)
  s = c_raise(SIGURG)
  call read_signal(SIGUSR1, r); if (r) call bad('USR1 set by HUP/URG')
  call read_signal(SIGUSR2, r); if (r) call bad('USR2 set by HUP/URG')
  call read_signal(SIGURG, r);  if (.not.r) call bad('URG not received')
  call read_signal(SIGHUP, r);  if (.not.r) call bad('HUP not received')
  call read_signal(SIGHUP, r);  if (r) call bad('HUP not cleared')
  call read_signal(SIGURG, r);  if (r) call bad('URG not cleared')
  s = c_raise(SIGUSR2)
  s = c_raise(SIGUSR1)
  call read_signal(SIGUSR2, r); if (.not.r) call bad('USR2 third not received')
  call read_signal(SIGUSR1, r); if (.not.r) call bad('USR1 second not received')
  unk = 99; call read_signal(unk, r); if (r) call bad('unknown 99 late')

  if (nfail == 0) then
    print '(a)', 'UNIT-OK'
  else
    print '(a,i0)', 'UNIT-FAILURES ', nfail
  end if
contains
  subroutine bad(msg)
    character(*), intent(in) :: msg
    print '(2a)', 'unit failure: ', msg
    nfail = nfail + 1
  end subroutine
end program
FEOF

mkdir -p "$SCRATCH/mod"
( cd "$SCRATCH" && "$FC" -cpp -ffree-line-length-none -J mod -c "$MOD" -o sh.o ) || fail "signal_handler.F90 does not compile standalone"
( cd "$SCRATCH" && "$FC" -cpp -I mod -J mod -c t.F90 -o t.o && "$FC" t.o sh.o -o t.x ) || fail "test program does not compile/link against module"
OUT="$(cd "$SCRATCH" && timeout 30 ./t.x 2>&1)"; RC=$?
echo "$OUT"
[[ $RC -eq 0 ]] || fail "test program exited with status $RC"
grep -qx 'UNIT-OK' <<<"$OUT" || fail "unit test failures"

echo PASS
exit 0
