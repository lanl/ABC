#!/bin/bash
# Hidden verifier: multi-line (newline-split) scalar messages in Truchas's
# logging service (TLS_warn / TLS_error / TLS_fatal).
#
# The logging module is compiled standalone together with the real
# truchas_env and string_utilities modules and small stubs for its parallel /
# output dependencies, then exercised by a driver program through its public
# interface. Both log devices (stdout and the .log file) are checked.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/src/truchas/utilities/truchas_logging_services.F90" ]]; then
  ROOT="$SRC"
elif [[ -f "$SRC/truchas/src/truchas/utilities/truchas_logging_services.F90" ]]; then
  ROOT="$SRC/truchas"
else
  fail "cannot locate src/truchas/utilities/truchas_logging_services.F90 under $SRC"
fi
UTIL="$ROOT/src/truchas/utilities"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
cd "$SCRATCH" || fail "cannot cd to scratch"

FC=""
for c in gfortran-11 gfortran; do
  if command -v "$c" >/dev/null 2>&1; then FC="$c"; break; fi
done
[[ -n "$FC" ]] || fail "no Fortran compiler found"
PY=""
for c in python3 /usr/bin/python3 python; do
  if command -v "$c" >/dev/null 2>&1; then PY="$c"; break; fi
done
[[ -n "$PY" ]] || fail "no python found"

cat > stubs.F90 <<'EOF'
module parallel_communication
  implicit none
  logical, save :: is_IOP = .true.
  integer, save :: nPE = 1, this_PE = 1
  interface broadcast
    module procedure broadcast_l
  end interface
contains
  logical function global_any (x)
    logical, intent(in) :: x
    global_any = x
  end function
  subroutine broadcast_l (x)
    logical, intent(inout) :: x
  end subroutine
end module parallel_communication

module truchas_danu_output_data
  implicit none
  type :: stub_outfile
  contains
    procedure :: close => stub_close
  end type
  type(stub_outfile), save :: outfile
contains
  subroutine stub_close (this)
    class(stub_outfile), intent(inout) :: this
  end subroutine
end module truchas_danu_output_data

module pgslib_module
  implicit none
contains
  subroutine pgslib_finalize
  end subroutine
  subroutine pgslib_abort
  end subroutine
end module pgslib_module

module utilities_module
  implicit none
contains
  subroutine timestamp (date_time)
    character(*), intent(out) :: date_time
    date_time = 'Sat 01Jan21 00:00:00 XXXXXXXXXXXXX'
  end subroutine
end module utilities_module

subroutine f90_assert (file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(3a,i0)') 'ASSERTION FAILED: ', file, ':', line
  stop 3
end subroutine
EOF

cat > driver.F90 <<'EOF'
program driver
  use truchas_logging_services
  use truchas_env, only: prefix
  implicit none
  character(len=1), parameter :: NL = achar(10)
  character(200) :: padded
  character(16) :: arr(2)
  character(1024) :: arg

  call get_command_argument(1, arg)
  prefix = trim(arg)
  call get_command_argument(2, arg)

  call TLS_initialize

  if (trim(arg) == 'fatal') then
    call TLS_info('@@CASE fatal')
    call TLS_fatal('fatal one' // NL // 'fatal two' // NL // 'fatal three')
    call TLS_info('@@NOT-REACHED')
    stop
  end if

  call TLS_info('@@CASE c1')
  call TLS_error('first line' // NL // 'second line' // NL // 'third line')
  call TLS_info('@@CASE c2')
  call TLS_warn('first line' // NL // 'second line' // NL // 'third line')
  call TLS_info('@@CASE c3')
  call TLS_error('just one line   ')
  call TLS_info('@@CASE c4')
  call TLS_warn('just one warning')
  call TLS_info('@@CASE c5')
  call TLS_warn('alpha' // NL)
  call TLS_info('@@CASE c6')
  call TLS_error('a' // NL // NL // 'b')
  call TLS_info('@@CASE c7')
  call TLS_error('x' // NL // '  indented' // NL // 'y')
  call TLS_info('@@CASE c8')
  arr(1) = 'm1'
  arr(2) = 'm2'
  call TLS_warn(arr)
  call TLS_info('@@CASE c9')
  padded = 'p' // NL // 'qq' // NL // 'r'
  call TLS_error(padded)
  call TLS_info('@@CASE c10')
  call TLS_error(NL // 'foo')
  call TLS_info('@@CASE c11')
  call TLS_warn('a' // NL // NL)
  call TLS_info('@@CASE c12')
  call TLS_error('')
  call TLS_info('@@CASE c13')
  call TLS_warn('one' // NL // 'two' // NL // 'three' // NL // 'four' // NL // 'five')
  call TLS_info('@@CASE c14')
  arr(1) = 'e1'
  arr(2) = 'e2'
  call TLS_error(arr)
  call TLS_info('@@CASE end')
  call TLS_finalize
end program driver
EOF

FFLAGS=(-cpp -ffree-line-length-none -fimplicit-none -DNDEBUG -I"$UTIL" -I"$SCRATCH" -J"$SCRATCH")
for f in "$SCRATCH/stubs.F90" "$UTIL/string_utilities.F90" "$UTIL/truchas_env.F90" \
         "$UTIL/truchas_logging_services.F90" "$SCRATCH/driver.F90"; do
  "$FC" "${FFLAGS[@]}" -c "$f" -o "$SCRATCH/$(basename "${f%.*}").o" >"$SCRATCH/compile.log" 2>&1 \
    || { cat "$SCRATCH/compile.log" >&2; fail "compilation of $(basename "$f") failed"; }
done
"$FC" -o driver stubs.o string_utilities.o truchas_env.o truchas_logging_services.o driver.o \
  >"$SCRATCH/compile.log" 2>&1 || { cat "$SCRATCH/compile.log" >&2; fail "link failed"; }

./driver "$SCRATCH/run" normal > stdout_normal.txt 2>stderr_normal.txt \
  || { cat stderr_normal.txt >&2; fail "driver (normal) exited non-zero"; }
./driver "$SCRATCH/frun" fatal > stdout_fatal.txt 2>stderr_fatal.txt
rc=$?
[[ $rc -ne 0 ]] || fail "TLS_fatal did not terminate with non-zero status"
[[ -f run.log && -f frun.log ]] || fail "log files not written"

"$PY" - "$SCRATCH" <<'EOF'
import sys, os
d = sys.argv[1]

def lines(path):
    with open(path, 'r', errors='replace') as f:
        return [l.rstrip() for l in f.read().split('\n')]

def cases(ls):
    out, cur = {}, None
    for l in ls:
        if l.startswith('@@CASE '):
            cur = l[len('@@CASE '):].strip()
            out[cur] = []
        elif cur is not None:
            out[cur].append(l)
    return out

E = 'ERROR: '
W = 'Warning: '
eb = ' ' * len(E)
wb = ' ' * len(W)
expect = {
    'c1':  [E + 'first line', eb + 'second line', eb + 'third line'],
    'c2':  [W + 'first line', wb + 'second line', wb + 'third line'],
    'c3':  [E + 'just one line'],
    'c4':  [W + 'just one warning'],
    'c5':  [W + 'alpha'],
    'c6':  [E + 'a', '', eb + 'b'],
    'c7':  [E + 'x', eb + '  indented', eb + 'y'],
    'c8':  [W + 'm1', wb + 'm2'],
    'c9':  [E + 'p', eb + 'qq', eb + 'r'],
    'c10': [E.rstrip(), eb + 'foo'],
    'c11': [W + 'a', ''],
    'c12': [E.rstrip()],
    'c13': [W + 'one', wb + 'two', wb + 'three', wb + 'four', wb + 'five'],
    'c14': [E + 'e1', eb + 'e2'],
}
expect = {k: [x.rstrip() for x in v] for k, v in expect.items()}

ok = True
for src in ('stdout_normal.txt', 'run.log'):
    got = cases(lines(os.path.join(d, src)))
    if 'end' not in got:
        print(f'[{src}] driver output incomplete'); ok = False
    for k, v in expect.items():
        g = got.get(k)
        if g != v:
            ok = False
            print(f'[{src}] case {k}: expected {v!r} got {g!r}')

for src in ('stdout_fatal.txt', 'frun.log'):
    got = cases(lines(os.path.join(d, src)))
    g = got.get('fatal')
    F = 'FATAL: '
    fb = ' ' * len(F)
    want = [F + 'fatal one', fb + 'fatal two', fb + 'fatal three']
    if g is None or g[:3] != want:
        ok = False
        print(f'[{src}] fatal case: expected first lines {want!r} got {g!r}')
    elif any(l.strip() == '@@NOT-REACHED' for l in g):
        ok = False
        print(f'[{src}] TLS_fatal returned')
    elif len(g) > 3 and g[3].startswith(fb) and g[3].strip():
        ok = False
        print(f'[{src}] fatal case: unexpected extra continuation line {g[3]!r}')

sys.exit(0 if ok else 1)
EOF
[[ $? -eq 0 ]] || fail "logging output did not match the required behaviour"

echo PASS
exit 0
