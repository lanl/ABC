#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no gfortran"

S="$SRC/src/truchas"
[[ -f $S/functions/vfunction_namelist.F90 ]] || fail "vfunction_namelist.F90 not found"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

cd "$SCRATCH" || fail "scratch"

cat > stubs.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  logical, public, save :: is_IOP = .true.
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1
  public :: broadcast, global_any, global_all
  interface broadcast
    module procedure bc_i0, bc_i1, bc_i2, bc_l0, bc_l1, bc_c0, bc_c1, bc_r0, bc_r1, bc_r2, bc_r3
  end interface
contains
  subroutine bc_i0(x); integer, intent(inout) :: x; end subroutine
  subroutine bc_i1(x); integer, intent(inout) :: x(:); end subroutine
  subroutine bc_i2(x); integer, intent(inout) :: x(:,:); end subroutine
  subroutine bc_l0(x); logical, intent(inout) :: x; end subroutine
  subroutine bc_l1(x); logical, intent(inout) :: x(:); end subroutine
  subroutine bc_c0(x); character(*), intent(inout) :: x; end subroutine
  subroutine bc_c1(x); character(*), intent(inout) :: x(:); end subroutine
  subroutine bc_r0(x); double precision, intent(inout) :: x; end subroutine
  subroutine bc_r1(x); double precision, intent(inout) :: x(:); end subroutine
  subroutine bc_r2(x); double precision, intent(inout) :: x(:,:); end subroutine
  subroutine bc_r3(x); double precision, intent(inout) :: x(:,:,:); end subroutine
  logical function global_any(x); logical, intent(in) :: x; global_any = x; end function
  logical function global_all(x); logical, intent(in) :: x; global_all = x; end function
end module

module truchas_logging_services
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_panic, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP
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
  subroutine warn_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'WARN: ', trim(m); end subroutine
  subroutine warn_a(m); character(*), intent(in) :: m(:); write(*,'(2a)') 'WARN: ', trim(m(1)); end subroutine
  subroutine err_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'ERROR: ', trim(m); end subroutine
  subroutine err_a(m); character(*), intent(in) :: m(:); write(*,'(2a)') 'ERROR: ', trim(m(1)); end subroutine
  subroutine TLS_fatal(m)
    character(*), intent(in) :: m
    write(*,'(2a)') 'VERIFY_FATAL: ', trim(m)
    flush(6)
    stop 3
  end subroutine
  subroutine TLS_panic(m)
    character(*), intent(in) :: m
    call TLS_fatal(m)
  end subroutine
  subroutine TLS_exit()
    stop 5
  end subroutine
  subroutine TLS_fatal_if_any(errc, m)
    logical, intent(in) :: errc
    character(*), intent(in) :: m
    if (errc) call TLS_fatal(m)
  end subroutine
  subroutine TLS_fatal_if_IOP(errc, m)
    logical, intent(in) :: errc
    character(*), intent(in) :: m
    if (errc) call TLS_fatal(m)
  end subroutine
end module

subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'VERIFY_FATAL: assertion failed ', file, ':', line
  flush(6)
  stop 4
end subroutine
EOF

cat > driver.F90 <<'EOF'
program driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use vfunction_namelist, only: read_vfunction_namelists
  use vector_func_class
  use vector_func_table, only: lookup_func
  implicit none
  character(256) :: infile, qfile, fname
  integer :: lun, qun, ios, j
  real(r8) :: x(4)
  real(r8), allocatable :: fx(:)
  class(vector_func), allocatable :: f
  call get_command_argument(1, infile)
  call get_command_argument(2, qfile)
  open(newunit=lun, file=trim(infile), action='read', status='old')
  call read_vfunction_namelists(lun)
  close(lun)
  write(*,'(a)') 'VERIFY_READ_OK'
  open(newunit=qun, file=trim(qfile), action='read', status='old')
  do
    read(qun,*,iostat=ios) fname, x
    if (ios /= 0) exit
    call lookup_func(trim(fname), f)
    if (.not.allocated(f)) then
      write(*,'(2a)') 'VERIFY_NOFUNC ', trim(fname)
      cycle
    end if
    fx = f%eval(x)
    write(*,'(a,1x,a,1x,i0,1x,i0,*(1x,es24.16))') 'VERIFY_EVAL', trim(fname), f%dim, size(fx), (fx(j), j=1,size(fx))
    write(*,'(a,1x,a,1x,i0,*(1x,es24.16))') 'VERIFY_COMP', trim(fname), f%dim, (f%eval_comp(j,x), j=1,f%dim)
  end do
end program
EOF

FL="-ffree-line-length-none -fimplicit-none -cpp -O0 -I$S/utilities -I$TPL/include -I$TPL/lib"
$FC $FL -c stubs.F90 > build.log 2>&1 || { cat build.log; fail "stub compile failed"; }
for f in utilities/kinds utilities/string_utilities utilities/input_utilities \
         functions/vector_func_class functions/vector_func_map_type \
         functions/const_vector_func_type functions/tabular_vector_func_type \
         functions/fptr_vector_func_type functions/vector_func_factories \
         functions/vector_func_table functions/vfunction_namelist; do
  [[ -f $S/$f.F90 ]] || fail "missing source $f.F90"
  $FC $FL -c "$S/$f.F90" >> build.log 2>&1 || { tail -40 build.log; fail "compile failed: $f"; }
done
$FC $FL -c driver.F90 >> build.log 2>&1 || { tail -40 build.log; fail "driver compile failed"; }
$FC -o drv *.o -L"$TPL/lib" -lpetaca -Wl,-rpath,"$TPL/lib" >> build.log 2>&1 || { tail -40 build.log; fail "link failed"; }

# run_case NAME expect(accept|reject) ; input in NAME.inp, queries in NAME.q
run_case() {
  local name=$1 expect=$2
  [[ -f $name.q ]] || : > "$name.q"
  ./drv "$name.inp" "$name.q" > "$name.out" 2>&1
  local rc=$?
  if [[ $expect == accept ]]; then
    if [[ $rc -ne 0 ]] || ! grep -q '^VERIFY_READ_OK' "$name.out"; then
      echo "case $name: valid input was rejected (rc=$rc)"; cat "$name.out"; return 1
    fi
  else
    if [[ $rc -eq 0 ]] || grep -q '^VERIFY_READ_OK' "$name.out"; then
      echo "case $name: invalid input was accepted"; cat "$name.out"; return 1
    fi
  fi
  return 0
}

# check_eval NAME FUNC DIM v1 v2 ... : checks Nth EVAL/COMP lines (in order) for FUNC
check_evals() {
  local name=$1
  python3 - "$name.out" "$name.exp" <<'PY' || return 1
import sys
out = open(sys.argv[1]).read().split('\n')
exp = [l.split() for l in open(sys.argv[2]) if l.strip()]
ev = [l.split()[1:] for l in out if l.startswith('VERIFY_EVAL')]
cp = [l.split()[1:] for l in out if l.startswith('VERIFY_COMP')]
nf = [l for l in out if l.startswith('VERIFY_NOFUNC')]
if nf:
    print("missing functions:", nf); sys.exit(1)
if len(ev) != len(exp) or len(cp) != len(exp):
    print("unexpected number of evaluations", len(ev), len(exp)); sys.exit(1)
ok = True
for e, c, x in zip(ev, cp, exp):
    fname, dim = x[0], int(x[1]); vals = [float(v) for v in x[2:]]
    if e[0] != fname or int(e[1]) != dim or int(e[2]) != dim or int(c[1]) != dim:
        print("dimension mismatch for", fname, "expected", dim, "got", e[1:3], c[1]); ok = False; continue
    got = [float(v) for v in e[3:]]; gotc = [float(v) for v in c[2:]]
    for g, gc, v in zip(got, gotc, vals):
        if abs(g - v) > 1e-12*max(1.0, abs(v)) or abs(gc - v) > 1e-12*max(1.0, abs(v)):
            print("value mismatch for", fname, "expected", vals, "got", got, gotc); ok = False; break
sys.exit(0 if ok else 1)
PY
}

status=0

# ---------- valid inputs ----------
cat > v1.inp <<'EOF'
This is a comment line ahead of the namelist
&VFUNCTION
  name = 'vel2'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 3.0
  tabular_data(2,:) = 1.0, 3.0, 7.0
  tabular_data(3,:) = -2.0, 0.0, 4.0
  tabular_dim = 2
/
&VFUNCTION
  name = 'scal'
  type = 'TABULAR'
  tabular_data(1,:) = -1.0, 1.0
  tabular_data(2,:) = 10.0, 20.0
/
&VFUNCTION
  name = 'v4'
  type = 'Tabular'
  tabular_data(:,1) = 0.0, 1.0, 2.0, 3.0, 4.0
  tabular_data(:,2) = 2.0, 3.0, 2.0, 1.0, 0.0
  tabular_data(:,3) = 4.0, 5.0, 6.0, 7.0, 8.0
  tabular_data(:,4) = 5.0, 5.0, 6.0, 9.0, 8.5
  tabular_dim = 3
/
&VFUNCTION
  name = 'flowdiv'
  type = 'div-radial-cyl-flow'
  axis = 0.0, 0.0, 1.0
/
EOF
cat > v1.q <<'EOF'
vel2   0.0  0.5  9.0  9.0
vel2   0.0  2.0  9.0  9.0
vel2   0.0 -1.0  9.0  9.0
vel2   0.0  5.0  9.0  9.0
scal   0.25 9.0  9.0  9.0
scal  -3.0  9.0  9.0  9.0
v4     9.0  9.0  1.0  9.0
v4     9.0  9.0  3.0  9.0
v4     9.0  9.0  4.5  9.0
v4     9.0  9.0  6.0  9.0
EOF
cat > v1.exp <<'EOF'
vel2 2 2.0 -1.0
vel2 2 5.0 2.0
vel2 2 1.0 -2.0
vel2 2 7.0 4.0
scal 1 16.25
scal 1 10.0
v4 4 2.0 2.0 2.0 2.0
v4 4 4.0 4.0 4.0 4.0
v4 4 5.0 6.0 8.0 8.25
v4 4 5.0 6.0 9.0 8.5
EOF
if run_case v1 accept; then check_evals v1 || { echo "case v1: wrong function values/dimension"; status=1; }; else status=1; fi

# full 10-row table (9 components)
{
  echo "&VFUNCTION"
  echo "  name = 'big', type = 'tabular'"
  echo "  tabular_data(1,:) = 0.0, 2.0"
  for r in 2 3 4 5 6 7 8 9 10; do echo "  tabular_data($r,:) = $r.0, $((r*3)).0"; done
  echo "/"
} > v2.inp
echo "big 1.0 0 0 0" > v2.q
{ printf 'big 9'; for r in 2 3 4 5 6 7 8 9 10; do python3 -c "print(' %r' % (($r+$r*3)/2.0), end='')"; done; echo; } > v2.exp
if run_case v2 accept; then check_evals v2 || { echo "case v2: wrong function values/dimension"; status=1; }; else status=1; fi

# ---------- invalid inputs (must be rejected) ----------
cat > n1.inp <<'EOF'
&VFUNCTION
  name = 'xonly', type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
/
EOF
run_case n1 reject || status=1

cat > n2.inp <<'EOF'
&VFUNCTION
  name = 'hole', type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,1) = 1.0
  tabular_data(2,3) = 3.0
  tabular_data(3,:) = 5.0, 6.0, 7.0
/
EOF
run_case n2 reject || status=1

cat > n3.inp <<'EOF'
&VFUNCTION
  name = 'short', type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
  tabular_data(3,:) = 5.0, 6.0
/
EOF
run_case n3 reject || status=1

cat > n4.inp <<'EOF'
&VFUNCTION
  name = 'gap', type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
  tabular_data(4,:) = 5.0, 6.0, 7.0
/
EOF
run_case n4 reject || status=1

cat > n5.inp <<'EOF'
&VFUNCTION
  name = 'onept', type = 'tabular'
  tabular_data(1,1) = 0.0
  tabular_data(2,1) = 1.0
/
EOF
run_case n5 reject || status=1

cat > n6.inp <<'EOF'
&VFUNCTION
  name = 'unordered', type = 'tabular'
  tabular_data(1,:) = 0.0, 2.0, 1.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
/
EOF
run_case n6 reject || status=1

cat > n7.inp <<'EOF'
&VFUNCTION
  name = 'nodata', type = 'tabular'
/
EOF
run_case n7 reject || status=1

cat > n8.inp <<'EOF'
&VFUNCTION
  name = 'xhole', type = 'tabular'
  tabular_data(1,1) = 0.0
  tabular_data(1,3) = 2.0
  tabular_data(2,:) = 1.0, 2.0, 3.0
/
EOF
run_case n8 reject || status=1

if [[ $status -ne 0 ]]; then
  echo FAIL
  exit 1
fi
echo PASS
exit 0
