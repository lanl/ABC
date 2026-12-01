#!/bin/bash
# Hidden verifier: TABULAR function type for the FUNCTION namelist.
# Builds the Truchas functions subsystem (plus a few utility modules) from
# $ABC_RUNNER_WORKSPACE against small stub modules for logging/parallel
# communication, then exercises the API and namelist reader behaviourally.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source root (tree root itself, or a truchas/ subdir).
ROOT=""
for cand in "$SRC" "$SRC/truchas"; do
  if [[ -d "$cand/src/truchas/functions" ]]; then ROOT="$cand"; break; fi
done
[[ -n "$ROOT" ]] || fail "cannot find src/truchas/functions under $SRC"
TS="$ROOT/src/truchas"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
command -v python3 >/dev/null 2>&1 || fail "python3 not available"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

B="$SCRATCH/build"; mkdir -p "$B"
cd "$B"

############################################################################
# Stub modules
############################################################################
cat > stubs.f90 <<'EOF'
module parallel_communication
  implicit none
  integer, save :: nPE = 1, this_PE = 1, IO_PE = 1, delta_IOP = 1
  logical, save :: is_IOP = .true.
  interface broadcast
    module procedure bcast_any
  end interface
  interface global_any
    module procedure gany
  end interface
  interface global_all
    module procedure gall
  end interface
contains
  subroutine bcast_any (a)
    type(*), intent(inout) :: a(..)
  end subroutine
  logical function gany (a)
    logical, intent(in) :: a(..)
    select rank (a)
    rank (0); gany = a
    rank (1); gany = any(a)
    rank (2); gany = any(a)
    rank default; gany = .false.
    end select
  end function
  logical function gall (a)
    logical, intent(in) :: a(..)
    select rank (a)
    rank (0); gall = a
    rank (1); gall = all(a)
    rank (2); gall = all(a)
    rank default; gall = .true.
    end select
  end function
end module

module truchas_logging_services
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_panic, TLS_fatal_if_any, TLS_fatal_if_IOP
  public :: TLS_debug, TLS_exit, TLS_set_verbosity, TLS_initialize, TLS_finalize
  public :: stub_nwarn, stub_nerror
  public :: TLS_VERB_SILENT, TLS_VERB_NORMAL, TLS_VERB_NOISY, TLS_verbosity
  integer, save :: stub_nwarn = 0, stub_nerror = 0
  integer, parameter :: TLS_VERB_SILENT = 0, TLS_VERB_NORMAL = 1, TLS_VERB_NOISY = 2
  integer, save :: TLS_verbosity = 1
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
    integer, intent(in) :: verbosity
  end subroutine
  subroutine info_s (message, verbosity)
    character(*), intent(in) :: message
    integer, intent(in), optional :: verbosity
    write(*,'(a)') 'INFO: ' // message
  end subroutine
  subroutine info_a (message, verbosity)
    character(*), intent(in) :: message(:)
    integer, intent(in), optional :: verbosity
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'INFO: ' // trim(message(j))
    end do
  end subroutine
  subroutine info_adv (message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    integer, intent(in), optional :: verbosity
    write(*,'(a)') 'INFO: ' // message
  end subroutine
  subroutine warn_s (message)
    character(*), intent(in) :: message
    stub_nwarn = stub_nwarn + 1
    write(*,'(a)') 'STUBWARN: ' // message
  end subroutine
  subroutine warn_a (message)
    character(*), intent(in) :: message(:)
    integer :: j
    stub_nwarn = stub_nwarn + 1
    do j = 1, size(message)
      write(*,'(a)') 'STUBWARN: ' // trim(message(j))
    end do
  end subroutine
  subroutine err_s (message)
    character(*), intent(in) :: message
    stub_nerror = stub_nerror + 1
    write(*,'(a)') 'STUBERROR: ' // message
  end subroutine
  subroutine err_a (message)
    character(*), intent(in) :: message(:)
    integer :: j
    stub_nerror = stub_nerror + 1
    do j = 1, size(message)
      write(*,'(a)') 'STUBERROR: ' // trim(message(j))
    end do
  end subroutine
  subroutine TLS_fatal (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUBFATAL: ' // message
    flush(6)
    stop 3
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
  subroutine TLS_panic (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUBPANIC: ' // message
    flush(6)
    stop 4
  end subroutine
  subroutine TLS_debug (message)
    character(*), intent(in) :: message
  end subroutine
  subroutine TLS_exit
    stop 0
  end subroutine
end module

subroutine f90_assert (file, line)
  use truchas_logging_services
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  call TLS_panic ('assertion failed')
end subroutine
EOF

FFLAGS=(-cpp -DNDEBUG -DM64 -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -ffree-line-length-none
        -I"$TS/utilities" -I"$TS/functions" -I"$B" -I"$TPL/lib" -J "$B")

$FC -c -J "$B" stubs.f90 -o "$B/stubs.o" > stubs.log 2>&1 || { cat stubs.log; fail "stub compile failed"; }

# Sources: a few utility modules plus every Fortran file in functions/
# (excluding the dynamic-loading type, which needs an external library).
SOURCES=("$TS/utilities/kinds.F90" "$TS/utilities/string_utilities.F90" "$TS/utilities/input_utilities.F90")
for f in "$TS"/functions/*.F90 "$TS"/functions/*.f90; do
  [[ -f "$f" ]] || continue
  case "$(basename "$f")" in dl_scalar_func_type.F90) continue;; esac
  SOURCES+=("$f")
done

# Multi-pass compile to resolve module dependency order.
pending=("${SOURCES[@]}")
OBJS=("$B/stubs.o")
for pass in $(seq 1 ${#SOURCES[@]}); do
  next=()
  for f in "${pending[@]}"; do
    obj="$B/$(basename "${f%.*}").o"
    if $FC -c "${FFLAGS[@]}" "$f" -o "$obj" > "$B/compile.log" 2>&1; then
      OBJS+=("$obj")
    else
      next+=("$f")
    fi
  done
  if (( ${#next[@]} == 0 )); then break; fi
  if (( ${#next[@]} == ${#pending[@]} )); then
    for f in "${next[@]}"; do echo "--- $f"; $FC -c "${FFLAGS[@]}" "$f" -o /dev/null 2>&1 | head -20; done
    # Optional/unrelated files may fail; the required ones are checked below.
    break
  fi
  pending=("${next[@]}")
done
for req in kinds scalar_func_class tabular_scalar_func_type scalar_func_factories scalar_func_map_type function_namelist; do
  [[ -f "$B/$req.o" ]] || fail "required module $req failed to compile"
done

LINKLIBS=(-L"$TPL/lib" -lpetaca -lyajl -Wl,-rpath,"$TPL/lib")

############################################################################
# 1. Programmatic API test
############################################################################
cat > api_test.f90 <<'EOF'
program api_test
  use kinds, only: r8
  use scalar_func_class
  use scalar_func_factories, only: alloc_tabular_scalar_func, new_tabular_scalar_func
  use tabular_scalar_func_type
  implicit none
  integer :: nfail = 0, d
  real(r8) :: xt(4), yt(4), arg(4)
  class(scalar_func), allocatable :: f
  class(scalar_func), pointer :: g
  type(tabular_scalar_func) :: h

  xt = [-2.0_r8, 0.0_r8, 1.0_r8, 4.0_r8]
  yt = [ 3.0_r8, -1.0_r8, 5.0_r8, 2.0_r8]

  !! Default dimension (first argument component)
  call alloc_tabular_scalar_func (f, xt, yt)
  call chk('alloc default mid', f%eval([0.5_r8, 100._r8, 100._r8, 100._r8]), 2.0_r8)
  call chk('alloc default lo',  f%eval([-9.0_r8, 0._r8, 0._r8, 0._r8]), 3.0_r8)
  call chk('alloc default hi',  f%eval([9.0_r8, 0._r8, 0._r8, 0._r8]), 2.0_r8)
  deallocate(f)
  g => new_tabular_scalar_func(xt, yt)
  call chk('new default mid', g%eval([-1.0_r8, 7._r8, 7._r8, 7._r8]), 1.0_r8)
  deallocate(g)
  h = tabular_scalar_func(xt, yt)
  call chk('ctor default', h%eval([2.5_r8, -50._r8, -50._r8, -50._r8]), 3.5_r8)

  !! Explicit dimension, all four components
  do d = 1, 4
    arg = 1000.0_r8
    arg(d) = 0.25_r8
    call alloc_tabular_scalar_func (f, xt, yt, d)
    call chk('alloc dim interior', f%eval(arg), 0.5_r8)
    arg(d) = 1.0_r8
    call chk('alloc dim node', f%eval(arg), 5.0_r8)
    arg = -1000.0_r8
    arg(d) = 2.5_r8
    call chk('alloc dim interior2', f%eval(arg), 3.5_r8)
    arg(d) = -7.0_r8
    call chk('alloc dim clamp lo', f%eval(arg), 3.0_r8)
    arg(d) = 40.0_r8
    call chk('alloc dim clamp hi', f%eval(arg), 2.0_r8)
    deallocate(f)

    arg = -3.0_r8
    arg(d) = -1.5_r8
    g => new_tabular_scalar_func(xt, yt, d)
    call chk('new dim', g%eval(arg), 2.0_r8)
    deallocate(g)

    h = tabular_scalar_func(xt, yt, d)
    arg = 0.0_r8
    arg(d) = 3.0_r8
    call chk('ctor dim', h%eval(arg), 3.0_r8)
  end do

  !! Shorter argument vector with dim=2
  call alloc_tabular_scalar_func (f, xt, yt, 2)
  call chk('short arg', f%eval([50.0_r8, 0.5_r8]), 2.0_r8)

  if (nfail == 0) then
    print '(a)', 'API_OK'
  else
    print '(a,i0)', 'API_FAILURES ', nfail
  end if

contains
  subroutine chk (label, got, expect)
    character(*), intent(in) :: label
    real(r8), intent(in) :: got, expect
    if (abs(got - expect) > 1.0e-12_r8 * max(1.0_r8, abs(expect))) then
      nfail = nfail + 1
      print '(a,2es24.15)', 'MISMATCH '//label, got, expect
    end if
  end subroutine
end program
EOF

if ! $FC "${FFLAGS[@]}" api_test.f90 "${OBJS[@]}" "${LINKLIBS[@]}" -o api_test > api_build.log 2>&1; then
  cat api_build.log | head -40
  fail "API test program does not compile/link (tabular_scalar_func / factory interfaces)"
fi
api_out="$(timeout 60 ./api_test 2>&1)"; api_rc=$?
echo "$api_out" | grep -v '^INFO' | head -40
[[ $api_rc -eq 0 ]] && grep -qx 'API_OK' <<<"$api_out" || fail "API behaviour test failed"
echo "verify: API test passed"

############################################################################
# 2. Namelist driver
############################################################################
cat > nml_driver.f90 <<'EOF'
program nml_driver
  use kinds, only: r8
  use scalar_func_class
  use function_namelist, only: read_function_namelists, lookup_func
  use truchas_logging_services, only: stub_nwarn
  implicit none
  character(len=512) :: inp, qfile
  character(len=64) :: fname
  integer :: lun, qun, ios
  real(r8) :: a(4)
  class(scalar_func), allocatable :: f

  call get_command_argument(1, inp)
  call get_command_argument(2, qfile)
  open(newunit=lun, file=trim(inp), action='read', status='old', form='formatted')
  call read_function_namelists (lun)
  print '(a)', 'READ_DONE'
  print '(a,i0)', 'NWARN ', stub_nwarn
  open(newunit=qun, file=trim(qfile), action='read', status='old')
  do
    read(qun, *, iostat=ios) fname, a
    if (ios /= 0) exit
    call lookup_func (trim(fname), f)
    if (.not.allocated(f)) then
      print '(a)', 'NOFUNC '//trim(fname)
    else
      print '(a,1x,es26.17)', 'VAL '//trim(fname), f%eval(a)
      deallocate(f)
    end if
  end do
  print '(a)', 'ALL_DONE'
end program
EOF
if ! $FC "${FFLAGS[@]}" nml_driver.f90 "${OBJS[@]}" "${LINKLIBS[@]}" -o nml_driver > nml_build.log 2>&1; then
  cat nml_build.log | head -40
  fail "namelist driver does not compile/link"
fi

T="$B/cases"; mkdir -p "$T"

# run_ok NAME : expects successful read, checks values (query lines: fname t x y z expected)
run_ok() {
  local name=$1 expect_warn=$2
  local out rc
  awk '{print $1, $2, $3, $4, $5}' "$T/$name.q" > "$T/$name.qq"
  out="$(cd "$T" && timeout 60 "$B/nml_driver" "$T/$name.inp" "$T/$name.qq" 2>&1)"; rc=$?
  if [[ $rc -ne 0 ]] || ! grep -qx 'ALL_DONE' <<<"$out"; then
    echo "$out" | tail -20
    fail "case $name: driver did not complete normally (rc=$rc)"
  fi
  local nwarn
  nwarn="$(sed -n 's/^NWARN \([0-9]*\)$/\1/p' <<<"$out" | head -1)"
  if [[ "$expect_warn" == "warn" && "${nwarn:-0}" -lt 1 ]]; then
    echo "$out" | tail -20
    fail "case $name: expected a warning, none issued"
  fi
  python3 - "$T/$name.q" <<PYEOF || { echo "$out" | grep -v '^INFO' | tail -20; fail "case $name: wrong function values"; }
import sys
out = """$out"""
vals = [l.split() for l in out.splitlines() if l.startswith('VAL ') or l.startswith('NOFUNC ')]
q = [l.split() for l in open(sys.argv[1]) if l.strip()]
if len(vals) != len(q):
    print("count mismatch", len(vals), len(q)); sys.exit(1)
bad = 0
for v, qq in zip(vals, q):
    if v[0] != 'VAL':
        print("missing function", qq[0]); bad += 1; continue
    got = float(v[2]); exp = float(qq[5])
    if abs(got - exp) > 1e-10 * max(1.0, abs(exp)):
        print("mismatch", qq, got); bad += 1
sys.exit(1 if bad else 0)
PYEOF
  echo "verify: case $name ok"
}

# run_fatal NAME : expects the namelist read to terminate with an error
run_fatal() {
  local name=$1
  local out rc
  : > "$T/$name.qq"
  out="$(cd "$T" && timeout 60 "$B/nml_driver" "$T/$name.inp" "$T/$name.qq" 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]] || grep -qx 'READ_DONE' <<<"$out"; then
    echo "$out" | tail -10
    fail "case $name: expected a fatal input error, but input was accepted"
  fi
  if ! grep -qE '^(STUBFATAL|STUBPANIC|STUBERROR)' <<<"$out"; then
    echo "$out" | tail -10
    fail "case $name: terminated abnormally without a Truchas error message (rc=$rc)"
  fi
  echo "verify: case $name correctly rejected"
}

# ---- ds9-style deck: flux depends on y-coordinate
cat > "$T/ds9like.inp" <<'EOF'
Header text before namelists.

&MESH
  mesh_file = 'whatever.gen'
/

&FUNCTION
  name = 'steady solution'
  type = 'polynomial'
  poly_coefficients(1) =  9.0, poly_exponents(:,1) = 0 0 0 0
  poly_coefficients(2) =  6.0, poly_exponents(:,2) = 0 1 1 0
/

&FUNCTION
  name = 'steady right flux'
  type = 'tabular'
  tabular_data = -1.0,  2.0
                  1.0, -1.0
  tabular_dim  = 3  ! y-coord
/
EOF
cat > "$T/ds9like.q" <<'EOF'
steady_right_flux 0 0 0 0 0
EOF
# Names with blanks can't be list-read; rewrite queries with quotes.
cat > "$T/ds9like.q" <<'EOF'
'steady right flux' 5.0 1.0 0.0 7.0 0.5
'steady right flux' 5.0 1.0 -1.0 7.0 2.0
'steady right flux' 5.0 1.0 1.0 7.0 -1.0
'steady right flux' 0.0 -1.0 0.5 -3.0 -0.25
'steady right flux' 0.0 0.3 -0.6 0.9 1.4
'steady right flux' 0.0 0.3 -5.0 0.9 2.0
'steady right flux' 0.0 0.3 5.0 0.9 -1.0
'steady solution' 0.0 1.0 0.5 0.0 12.0
EOF
# query file columns: name t x y z expected  (awk in run_ok must keep quoted names)
run_ok_quoted() {
  local name=$1 expect_warn=$2
  python3 - "$T/$name.q" "$T/$name.qq" <<'PYEOF'
import sys, shlex
with open(sys.argv[1]) as fi, open(sys.argv[2], 'w') as fo:
    for l in fi:
        if not l.strip(): continue
        p = shlex.split(l)
        fo.write("'%s' %s %s %s %s\n" % (p[0], p[1], p[2], p[3], p[4]))
PYEOF
  python3 - "$T/$name.q" "$T/$name.exp" <<'PYEOF'
import sys, shlex
with open(sys.argv[1]) as fi, open(sys.argv[2], 'w') as fo:
    for l in fi:
        if not l.strip(): continue
        p = shlex.split(l)
        fo.write("%s %s\n" % (p[0].replace(' ', '_'), p[5]))
PYEOF
  local out rc
  out="$(cd "$T" && timeout 60 "$B/nml_driver" "$T/$name.inp" "$T/$name.qq" 2>&1)"; rc=$?
  if [[ $rc -ne 0 ]] || ! grep -qx 'ALL_DONE' <<<"$out"; then
    echo "$out" | grep -v '^INFO' | tail -20
    fail "case $name: driver did not complete normally (rc=$rc)"
  fi
  local nwarn
  nwarn="$(sed -n 's/^NWARN \([0-9]*\)$/\1/p' <<<"$out" | head -1)"
  if [[ "$expect_warn" == "warn" && "${nwarn:-0}" -lt 1 ]]; then
    echo "$out" | grep -v '^INFO' | tail -20
    fail "case $name: expected a warning, none issued"
  fi
  if [[ "$expect_warn" == "nowarn" && "${nwarn:-0}" -ne 0 ]]; then
    echo "$out" | grep -v '^INFO' | tail -20
    fail "case $name: unexpected warning issued"
  fi
  printf '%s\n' "$out" > "$T/$name.out"
  python3 - "$T/$name.out" "$T/$name.exp" <<'PYEOF' || { grep -v '^INFO' "$T/$name.out" | tail -20; fail "case $name: wrong function values"; }
import sys
out = open(sys.argv[1]).read().splitlines()
vals = [l for l in out if l.startswith('VAL ') or l.startswith('NOFUNC ')]
exp = [l.split() for l in open(sys.argv[2]) if l.strip()]
if len(vals) != len(exp):
    print("count mismatch", len(vals), len(exp)); sys.exit(1)
bad = 0
for v, e in zip(vals, exp):
    if v.startswith('NOFUNC'):
        print("missing function:", v); bad += 1; continue
    got = float(v.split()[-1]); x = float(e[1])
    if abs(got - x) > 1e-10 * max(1.0, abs(x)):
        print("mismatch for", e[0], "got", got, "expected", x); bad += 1
sys.exit(1 if bad else 0)
PYEOF
  echo "verify: case $name ok"
}

run_ok_quoted ds9like any

# ---- default dim (time), uppercase/mixed case type
cat > "$T/default_dim.inp" <<'EOF'
&FUNCTION
  name = 'ramp'
  type = 'TABULAR'
  tabular_data = 1.0, 10.0,
                 5.0, -6.0
/
&FUNCTION
  name = 'ramp2'
  type = 'Tabular'
  tabular_data(:,1) = 0.0, 1.0
  tabular_data(:,2) = 2.0, 5.0
  tabular_dim = 1
/
EOF
cat > "$T/default_dim.q" <<'EOF'
'ramp' -1.0 99.0 99.0 99.0 10.0
'ramp' 1.0 99.0 99.0 99.0 10.0
'ramp' 2.0 99.0 99.0 99.0 6.0
'ramp' 4.5 -99.0 -99.0 -99.0 -4.0
'ramp' 5.0 -99.0 -99.0 -99.0 -6.0
'ramp' 25.0 0.0 0.0 0.0 -6.0
'ramp2' 1.5 9.0 9.0 9.0 4.0
'ramp2' 3.0 9.0 9.0 9.0 5.0
'ramp2' -3.0 9.0 9.0 9.0 1.0
EOF
run_ok_quoted default_dim any

# ---- dim = 2 and 4
cat > "$T/xz_dims.inp" <<'EOF'
&FUNCTION
  name = 'fx'
  type = 'tabular'
  tabular_data = -2.0, 4.0, 2.0, 8.0
  tabular_dim = 2
/
&FUNCTION
  name = 'fz'
  type = 'tabular'
  tabular_dim = 4
  tabular_data = 1.0, 1.0, 2.0, 3.0
/
EOF
cat > "$T/xz_dims.q" <<'EOF'
'fx' 100.0 -1.0 100.0 100.0 5.0
'fx' -100.0 1.5 -100.0 -100.0 7.5
'fx' 0.0 -3.0 0.0 0.0 4.0
'fx' 0.0 3.0 0.0 0.0 8.0
'fz' 1.75 1.75 1.75 1.25 1.5
'fz' 0.0 0.0 0.0 0.0 1.0
'fz' 9.0 9.0 1.0 5.0 3.0
EOF
run_ok_quoted xz_dims any

# ---- warnings for tabular keywords on other types; poly still correct
cat > "$T/warn_data.inp" <<'EOF'
&FUNCTION
  name = 'p'
  type = 'polynomial'
  poly_coefficients(1) = 2.0, poly_exponents(:,1) = 1 0 0 0
  tabular_data = 0.0, 1.0, 1.0, 2.0
/
EOF
cat > "$T/warn_data.q" <<'EOF'
'p' 3.0 0.0 0.0 0.0 6.0
EOF
run_ok_quoted warn_data warn

cat > "$T/warn_dim.inp" <<'EOF'
&FUNCTION
  name = 'p'
  type = 'polynomial'
  poly_coefficients(1) = 2.0, poly_exponents(:,1) = 1 0 0 0
  tabular_dim = 3
/
EOF
cp "$T/warn_data.q" "$T/warn_dim.q"
run_ok_quoted warn_dim warn

cat > "$T/nowarn.inp" <<'EOF'
&FUNCTION
  name = 'p'
  type = 'polynomial'
  poly_coefficients(1) = 2.0, poly_exponents(:,1) = 1 0 0 0
/
EOF
cp "$T/warn_data.q" "$T/nowarn.q"
run_ok_quoted nowarn nowarn

# ---- fatal error cases
cat > "$T/empty.inp" <<'EOF'
&FUNCTION
  name = 'e'
  type = 'tabular'
/
EOF
run_fatal empty

cat > "$T/empty_dim.inp" <<'EOF'
&FUNCTION
  name = 'e'
  type = 'tabular'
  tabular_dim = 2
/
EOF
run_fatal empty_dim

cat > "$T/unpacked_hole.inp" <<'EOF'
&FUNCTION
  name = 'u'
  type = 'tabular'
  tabular_data(:,2) = 2.0, 3.0
/
EOF
run_fatal unpacked_hole

cat > "$T/unpacked_partial.inp" <<'EOF'
&FUNCTION
  name = 'u'
  type = 'tabular'
  tabular_data = 0.0, 1.0, 2.0
/
EOF
run_fatal unpacked_partial

cat > "$T/unordered.inp" <<'EOF'
&FUNCTION
  name = 'o'
  type = 'tabular'
  tabular_data = 2.0, 1.0, 1.0, 5.0
/
EOF
run_fatal unordered

cat > "$T/duplicate.inp" <<'EOF'
&FUNCTION
  name = 'o'
  type = 'tabular'
  tabular_data = 1.0, 1.0, 1.0, 5.0
/
EOF
run_fatal duplicate

cat > "$T/dim_zero.inp" <<'EOF'
&FUNCTION
  name = 'd'
  type = 'tabular'
  tabular_data = 0.0, 1.0, 1.0, 2.0
  tabular_dim = 0
/
EOF
run_fatal dim_zero

cat > "$T/dim_neg.inp" <<'EOF'
&FUNCTION
  name = 'd'
  type = 'tabular'
  tabular_data = 0.0, 1.0, 1.0, 2.0
  tabular_dim = -2
/
EOF
run_fatal dim_neg

echo "verify: all checks passed"
echo PASS
