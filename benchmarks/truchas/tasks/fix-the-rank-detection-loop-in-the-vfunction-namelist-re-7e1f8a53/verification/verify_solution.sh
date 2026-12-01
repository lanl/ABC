#!/bin/bash
# Hidden verifier: VFUNCTION namelist TABULAR input.
# Compiles the real VFUNCTION namelist reader and the real vector-function
# modules from $ABC_RUNNER_WORKSPACE in isolation (with stub parallel/logging
# modules) and drives it with a set of positive and negative input decks.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no Fortran compiler"

T="$SRC/src/truchas"
[[ -d $T ]] || fail "no src/truchas in workspace"

findsrc() {
  local f
  f=$(find "$T" -name "$1" -not -path '*/Test/*' -not -path '*/test/*' | sort | head -1)
  [[ -n $f ]] || fail "source file $1 not found"
  echo "$f"
}

ASSERT_DIR=$(dirname "$(findsrc f90_assert.fpp)")

cd "$SCRATCH" || fail "cd scratch"

cat > stub_parallel.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  logical, public, parameter :: is_IOP = .true.
  integer, public, parameter :: nPE = 1, this_PE = 1, io_PE = 1
  public :: broadcast, global_any, global_all, global_sum
  interface broadcast
    module procedure bcast_any
  end interface
  interface global_any
    module procedure gany_s, gany_v
  end interface
  interface global_all
    module procedure gall_s, gall_v
  end interface
  interface global_sum
    module procedure gsum_i, gsum_iv
  end interface
contains
  subroutine bcast_any(x)
    type(*), intent(inout) :: x(..)
  end subroutine
  logical function gany_s(a); logical, intent(in) :: a; gany_s = a; end function
  logical function gany_v(a); logical, intent(in) :: a(:); gany_v = any(a); end function
  logical function gall_s(a); logical, intent(in) :: a; gall_s = a; end function
  logical function gall_v(a); logical, intent(in) :: a(:); gall_v = all(a); end function
  integer function gsum_i(a); integer, intent(in) :: a; gsum_i = a; end function
  integer function gsum_iv(a); integer, intent(in) :: a(:); gsum_iv = sum(a); end function
end module parallel_communication
EOF

cat > stub_tls.F90 <<'EOF'
module truchas_logging_services
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_abort, TLS_panic, TLS_exit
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
  subroutine info_s(m); character(*), intent(in) :: m; end subroutine
  subroutine info_a(m); character(*), intent(in) :: m(:); end subroutine
  subroutine info_adv(m, advance); character(*), intent(in) :: m; logical, intent(in) :: advance; end subroutine
  subroutine warn_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'WARN: ', m; end subroutine
  subroutine warn_a(m); character(*), intent(in) :: m(:); end subroutine
  subroutine err_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'ERROR: ', m; end subroutine
  subroutine err_a(m); character(*), intent(in) :: m(:); end subroutine
  subroutine TLS_fatal(m)
    character(*), intent(in) :: m
    write(*,'(2a)') 'FATAL: ', m
    flush(6)
    error stop 3
  end subroutine
  subroutine TLS_abort(m)
    character(*), intent(in) :: m
    write(*,'(2a)') 'FATAL: ', m
    flush(6)
    error stop 3
  end subroutine
  subroutine TLS_panic(m)
    character(*), intent(in) :: m
    write(*,'(2a)') 'FATAL: ', m
    flush(6)
    error stop 3
  end subroutine
  subroutine TLS_exit
    error stop 3
  end subroutine
end module truchas_logging_services

subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,i0)') 'ASSERT FAILED: ', line
  error stop 4
end subroutine
EOF

cat > driver.F90 <<'EOF'
program driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use vfunction_namelist, only: read_vfunction_namelists
  use vector_func_table, only: lookup_func
  use vector_func_class
  implicit none
  integer :: lun, ios, i, n
  character(256) :: deck, qfile, fname
  class(vector_func), allocatable :: f
  real(r8) :: x(3)
  real(r8), allocatable :: fx(:)

  call get_command_argument(1, deck)
  call get_command_argument(2, qfile)
  open(newunit=lun, file=trim(deck), status='old', action='read', iostat=ios)
  if (ios /= 0) error stop 9
  call read_vfunction_namelists(lun)
  close(lun)
  write(*,'(a)') 'READ_OK'

  open(newunit=lun, file=trim(qfile), status='old', action='read')
  do
    read(lun,*,iostat=ios) fname, x
    if (ios /= 0) exit
    call lookup_func(trim(fname), f)
    if (.not.allocated(f)) then
      write(*,'(3a)') 'NOFUNC ', trim(fname)
      cycle
    end if
    n = f%dim
    fx = f%eval(x)
    write(*,'(a,1x,a,1x,i0,*(1x,es24.16))') 'EVAL', trim(fname), n, (fx(i), i=1,size(fx))
  end do
  close(lun)
end program driver
EOF

FFLAGS=(-cpp -ffree-line-length-none -fimplicit-none -O0 -I"$ASSERT_DIR" -I/opt/truchas-tpl/lib -I"$SCRATCH")
SRCS=(
  "$SCRATCH/stub_parallel.F90"
  "$SCRATCH/stub_tls.F90"
  "$(findsrc kinds.F90)"
  "$(findsrc string_utilities.F90)"
  "$(findsrc input_utilities.F90)"
  "$(findsrc vector_func_class.F90)"
  "$(findsrc vector_func_map_type.F90)"
  "$(findsrc vector_func_table.F90)"
  "$(findsrc const_vector_func_type.F90)"
  "$(findsrc tabular_vector_func_type.F90)"
  "$(findsrc fptr_vector_func_type.F90)"
  "$(findsrc vector_func_factories.F90)"
  "$(findsrc vfunction_namelist.F90)"
  "$SCRATCH/driver.F90"
)
OBJS=()
for s in "${SRCS[@]}"; do
  o="$SCRATCH/$(basename "${s%.*}").o"
  if ! "$FC" "${FFLAGS[@]}" -c "$s" -o "$o" > "$SCRATCH/compile.log" 2>&1; then
    cat "$SCRATCH/compile.log"
    fail "compilation of $(basename "$s") failed"
  fi
  OBJS+=("$o")
done
if ! "$FC" -o "$SCRATCH/driver" "${OBJS[@]}" -L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib -lpetaca -lyajl > "$SCRATCH/link.log" 2>&1; then
  "$FC" -o "$SCRATCH/driver" "${OBJS[@]}" > "$SCRATCH/link.log" 2>&1 || { cat "$SCRATCH/link.log"; fail "link failed"; }
fi

NFAIL=0
# run_case NAME EXPECT(ok|fatal) DECK QUERIES EXPECTED
#  EXPECTED lines: "fname dim v1 v2 ..."
run_case() {
  local name=$1 expect=$2 deck=$3 queries=$4 expected=$5
  local d="$SCRATCH/case_$name"
  mkdir -p "$d"
  printf '%s\n' "$deck" > "$d/deck.inp"
  printf '%s\n' "$queries" > "$d/q.txt"
  printf '%s\n' "$expected" > "$d/exp.txt"
  (cd "$d" && timeout 60 "$SCRATCH/driver" deck.inp q.txt > out.txt 2>&1)
  local rc=$?
  if [[ $expect == fatal ]]; then
    if [[ $rc -ne 0 ]] && grep -q '^ *FATAL:' "$d/out.txt" && ! grep -q READ_OK "$d/out.txt"; then
      echo "case $name: ok (rejected as expected)"
    else
      echo "case $name: FAILED - expected fatal input error (rc=$rc)"; sed 's/^/    /' "$d/out.txt" | head -20
      NFAIL=$((NFAIL+1))
    fi
    return
  fi
  if [[ $rc -ne 0 ]] || ! grep -q READ_OK "$d/out.txt"; then
    echo "case $name: FAILED - valid input rejected (rc=$rc)"; sed 's/^/    /' "$d/out.txt" | head -20
    NFAIL=$((NFAIL+1)); return
  fi
  if python3 - "$d/out.txt" "$d/exp.txt" <<'PY'
import sys
out=[l.split() for l in open(sys.argv[1]) if l.startswith('EVAL') or l.startswith('NOFUNC')]
exp=[l.split() for l in open(sys.argv[2]) if l.strip()]
if len(out)!=len(exp):
    print("    eval count mismatch", len(out), len(exp)); sys.exit(1)
ok=True
for o,e in zip(out,exp):
    if o[0]!='EVAL':
        print("    missing function", o); ok=False; continue
    if o[1]!=e[0] or int(o[2])!=int(e[1]):
        print("    name/dim mismatch got", o[1:3], "want", e[:2]); ok=False; continue
    got=[float(v) for v in o[3:]]; want=[float(v) for v in e[2:]]
    if len(got)!=len(want) or any(abs(g-w)>1e-12*max(1.0,abs(w)) for g,w in zip(got,want)):
        print("    value mismatch for", e[0], "got", got, "want", want); ok=False
sys.exit(0 if ok else 1)
PY
  then
    echo "case $name: ok"
  else
    echo "case $name: FAILED - wrong function values"; NFAIL=$((NFAIL+1))
  fi
}

# ---------------- positive cases ----------------
run_case scalar_rows ok \
"&VFUNCTION
  name = 'v1'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,:) = 1.0, 3.0, 2.0
/" \
"v1 0.5 9.0 9.0
v1 1.5 9.0 9.0
v1 -1.0 0.0 0.0
v1 5.0 0.0 0.0
v1 1.0 0.0 0.0" \
"v1 1 2.0
v1 1 2.5
v1 1 1.0
v1 1 2.0
v1 1 3.0"

run_case columns_3vec ok \
"&VFUNCTION
  name = 'vel'
  type = 'TABULAR'
  tabular_data(1:4,1) = 0.0, 1.0, 0.0, 0.0
  tabular_data(1:4,2) = 2.0, 3.0, 2.0, -2.0
  tabular_data(1:4,3) = 4.0, 1.0, 4.0, 0.0
/" \
"vel 1.0 0.0 0.0
vel 3.0 7.0 7.0
vel 10.0 0.0 0.0" \
"vel 3 2.0 1.0 -1.0
vel 3 2.0 3.0 -1.0
vel 3 1.0 4.0 0.0"

run_case tabular_dim ok \
"&VFUNCTION
  name = 'gy'
  type = 'tabular'
  tabular_data(1,:) = -1.0, 1.0
  tabular_data(2,:) = 0.0, 4.0
  tabular_data(3,:) = 10.0, 20.0
  tabular_dim = 2
/" \
"gy 100.0 0.5 -100.0
gy -100.0 -1.0 100.0" \
"gy 2 3.0 17.5
gy 2 0.0 10.0"

run_case multi ok \
"&VFUNCTION
  name = 'a'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 10.0
  tabular_data(2,:) = 0.0, 5.0
  tabular_data(3,:) = 1.0, 1.0
/

&VFUNCTION
  name = 'radial'
  type = 'div-radial-cyl-flow'
  axis = 0, 0, 1
/

&VFUNCTION
  name = 'b'
  type = 'tabular'
  tabular_data(1,1:5) = 0.0, 1.0, 2.0, 3.0, 4.0
  tabular_data(2,1:5) = 0.0, 1.0, 4.0, 9.0, 16.0
/" \
"a 4.0 0.0 0.0
b 2.5 0.0 0.0
b 3.25 0.0 0.0
radial 2.0 0.0 0.0" \
"a 2 2.0 1.0
b 1 6.5
b 1 10.75
radial 3 0.5 0.0 0.0"

run_case max_rows ok \
"&VFUNCTION
  name = 'big'
  type = 'tabular'
  tabular_data(:,1) = 0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0
  tabular_data(:,2) = 1.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0
/" \
"big 0.5 0.0 0.0" \
"big 9 2.0 3.0 4.0 5.0 6.0 7.0 8.0 9.0 10.0"

# ---------------- negative cases ----------------
run_case neg_empty fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
/" "" ""

run_case neg_one_point fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(:,1) = 0.0, 1.0
/" "" ""

run_case neg_unordered fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 2.0, 1.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
/" "" ""

run_case neg_repeated_x fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 1.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
/" "" ""

run_case neg_hole fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,1) = 1.0
  tabular_data(2,3) = 3.0
/" "" ""

run_case neg_hole_middle_row fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,1:2) = 1.0, 2.0
  tabular_data(3,:) = 1.0, 2.0, 3.0
/" "" ""

run_case neg_short_last_row fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
  tabular_data(3,1:2) = 1.0, 2.0
/" "" ""

run_case neg_x_only fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
/" "" ""

run_case neg_dim_zero fatal \
"&VFUNCTION
  name = 'e'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0
  tabular_data(2,:) = 1.0, 2.0
  tabular_dim = 0
/" "" ""

if [[ $NFAIL -ne 0 ]]; then
  echo "verify: $NFAIL case(s) failed"
  echo FAIL
  exit 1
fi
echo PASS
exit 0
