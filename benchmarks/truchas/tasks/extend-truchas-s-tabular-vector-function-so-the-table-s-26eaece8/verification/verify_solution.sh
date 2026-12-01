#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ ! -d $SRC/src/truchas && -d $SRC/truchas/src/truchas ]]; then SRC=$SRC/truchas; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f $SRC/src/truchas/functions/tabular_vector_func_type.F90 ]] || fail "Truchas source tree not found at $SRC"
FC=$(command -v gfortran-11 || command -v gfortran || true)
[[ -n $FC ]] || fail "no Fortran compiler"

# The vector-function modules under test (and their in-tree dependencies) are
# compiled standalone from the solver's tree.  The MPI communication and
# logging layers are replaced by serial stubs in which TLS_fatal terminates the
# program with a nonzero exit status.
B=$SCRATCH/build
mkdir -p "$B"
cat > "$SCRATCH/stubs.F90" <<'@@EOF_STUBS@@'
module parallel_communication
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  implicit none
  private
  public :: broadcast, init_parallel_communication, halt_parallel_communication
  public :: global_any, global_all
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1, delta_IOP = 1
  logical, public, save :: is_IOP = .true.
  interface broadcast
    module procedure bc_i0, bc_i1, bc_i2, bc_l0, bc_l1, bc_c0, bc_c1, bc_r0, bc_r1, bc_r2, bc_r3
  end interface
contains
  subroutine init_parallel_communication
  end subroutine
  subroutine halt_parallel_communication
  end subroutine
  logical function global_any(a)
    logical, intent(in) :: a
    global_any = a
  end function
  logical function global_all(a)
    logical, intent(in) :: a
    global_all = a
  end function
  subroutine bc_i0(a)
    integer, intent(inout) :: a
  end subroutine
  subroutine bc_i1(a)
    integer, intent(inout) :: a(:)
  end subroutine
  subroutine bc_i2(a)
    integer, intent(inout) :: a(:,:)
  end subroutine
  subroutine bc_l0(a)
    logical, intent(inout) :: a
  end subroutine
  subroutine bc_l1(a)
    logical, intent(inout) :: a(:)
  end subroutine
  subroutine bc_c0(a)
    character(*), intent(inout) :: a
  end subroutine
  subroutine bc_c1(a)
    character(*), intent(inout) :: a(:)
  end subroutine
  subroutine bc_r0(a)
    real(r8), intent(inout) :: a
  end subroutine
  subroutine bc_r1(a)
    real(r8), intent(inout) :: a(:)
  end subroutine
  subroutine bc_r2(a)
    real(r8), intent(inout) :: a(:,:)
  end subroutine
  subroutine bc_r3(a)
    real(r8), intent(inout) :: a(:,:,:)
  end subroutine
end module parallel_communication

module truchas_logging_services
  implicit none
  private
  public :: TLS_initialize, TLS_finalize, TLS_set_verbosity, TLS_info, TLS_warn, TLS_error
  public :: TLS_fatal, TLS_panic, TLS_exit, TLS_fatal_if_any, TLS_fatal_if_IOP, TLS_debug
  type, public :: verb_level
    integer :: level = 1
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  interface TLS_info
    module procedure info_s, info_a, info_adv
  end interface
  interface TLS_warn
    module procedure warn_s, warn_a
  end interface
  interface TLS_error
    module procedure error_s, error_a
  end interface
contains
  subroutine TLS_initialize
  end subroutine
  subroutine TLS_finalize
  end subroutine
  subroutine TLS_set_verbosity(v)
    type(verb_level), intent(in) :: v
  end subroutine
  subroutine info_s(message, verbosity)
    character(*), intent(in) :: message
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') trim(message)
  end subroutine
  subroutine info_a(message, verbosity)
    character(*), intent(in) :: message(:)
    type(verb_level), intent(in), optional :: verbosity
    integer :: n
    do n = 1, size(message)
      write(*,'(a)') trim(message(n))
    end do
  end subroutine
  subroutine info_adv(message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') trim(message)
  end subroutine
  subroutine warn_s(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'Warning: ', trim(message)
  end subroutine
  subroutine warn_a(message)
    character(*), intent(in) :: message(:)
    write(*,'(2a)') 'Warning: ', trim(message(1))
  end subroutine
  subroutine error_s(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'ERROR: ', trim(message)
  end subroutine
  subroutine error_a(message)
    character(*), intent(in) :: message(:)
    write(*,'(2a)') 'ERROR: ', trim(message(1))
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'FATAL: ', trim(message)
    call exit(1)
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'PANIC: ', trim(message)
    call exit(2)
  end subroutine
  subroutine TLS_exit
    call exit(0)
  end subroutine
  subroutine TLS_fatal_if_any(errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_fatal_if_IOP(errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_debug(message)
    character(*), intent(in) :: message
  end subroutine
end module truchas_logging_services

subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(3a,i0)') 'Assertion failed at ', file, ':', line
  call exit(3)
end subroutine
@@EOF_STUBS@@
cat > "$SCRATCH/resolve.py" <<'@@EOF_RESOLVE@@'
import sys, os, re
root, stubbed = sys.argv[1], set(sys.argv[2].split(','))
roots = sys.argv[3:]
mod_re = re.compile(r'^\s*module\s+(\w+)\s*(!.*)?$', re.I)
use_re = re.compile(r'^\s*use\s*(?:,\s*(intrinsic|non_intrinsic)\s*)?(?:::)?\s*(\w+)', re.I)
modfile, uses = {}, {}
for d, _, fs in os.walk(os.path.join(root, 'src', 'truchas')):
    if os.sep + 'Test' in d or os.sep + 'test' in d: continue
    for f in fs:
        if not f.lower().endswith(('.f90',)): continue
        p = os.path.join(d, f)
        try: txt = open(p, errors='replace').read().splitlines()
        except Exception: continue
        for l in txt:
            m = mod_re.match(l)
            if m and m.group(1).lower() != 'procedure':
                modfile.setdefault(m.group(1).lower(), p)
def deps(p):
    out = []
    for l in open(p, errors='replace').read().splitlines():
        m = use_re.match(l)
        if m and (m.group(1) or '').lower() != 'intrinsic':
            out.append(m.group(2).lower())
    return out
order, seen = [], set()
def visit(p, stack=()):
    if p in seen: return
    seen.add(p)
    for m in deps(p):
        if m in stubbed or m in ('iso_fortran_env','iso_c_binding','ieee_arithmetic','ieee_exceptions'): continue
        if m in modfile: visit(modfile[m])
    order.append(p)
for r in roots:
    visit(modfile[r.lower()])
print('\n'.join(order))
@@EOF_RESOLVE@@
cat > "$SCRATCH/unit.F90" <<'@@EOF_UNIT@@'
program test_tabular_vfunc_arg

  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use vector_func_class
  use vector_func_factories
  use tabular_vector_func_type
  implicit none

  integer :: nfail = 0
  real(r8) :: xt(3), yt(2,3)

  xt = [0.0_r8, 1.0_r8, 3.0_r8]
  yt(:,1) = [1.0_r8, 10.0_r8]
  yt(:,2) = [3.0_r8, 20.0_r8]
  yt(:,3) = [7.0_r8, -20.0_r8]

  call test_ctor_default
  call test_ctor_arg
  call test_alloc_factory
  call test_new_factory

  if (nfail == 0) then
    write(*,'(a)') 'ALL TESTS PASSED'
    stop 0
  else
    write(*,'(a,i0,a)') 'FAILED ', nfail, ' checks'
    error stop 1
  end if

contains

  !! Reference: piecewise-linear interpolation of the table, clamped
  subroutine ref(t, fx)
    real(r8), intent(in) :: t
    real(r8), intent(out) :: fx(2)
    integer :: j
    if (t <= xt(1)) then
      fx = yt(:,1)
    else if (t >= xt(3)) then
      fx = yt(:,3)
    else
      do j = 1, 2
        if (t <= xt(j+1)) exit
      end do
      fx = ((xt(j+1)-t)*yt(:,j) + (t-xt(j))*yt(:,j+1))/(xt(j+1)-xt(j))
    end if
  end subroutine ref

  subroutine check(label, f, arg)
    character(*), intent(in) :: label
    class(vector_func), intent(in) :: f
    integer, intent(in) :: arg
    real(r8) :: pts(7), x(3), fx(2), fr(2), other(2)
    integer :: k, i, m
    if (f%dim /= 2) then
      call fail(label//': wrong dim')
      return
    end if
    pts = [-2.0_r8, 0.0_r8, 0.25_r8, 1.0_r8, 2.5_r8, 3.0_r8, 9.0_r8]
    other = [-5.0_r8, 50.0_r8]
    do k = 1, size(pts)
      do m = 1, 2
        x = other(m)
        x(arg) = pts(k)
        call ref(pts(k), fr)
        fx = f%eval(x)
        if (any(abs(fx-fr) > 1.0e-12_r8*(1+abs(fr)))) then
          write(*,*) label, ': eval mismatch at', x, ' got', fx, ' expected', fr
          call fail(label//': eval')
        end if
        do i = 1, 2
          if (abs(f%eval_comp(i,x)-fr(i)) > 1.0e-12_r8*(1+abs(fr(i)))) then
            write(*,*) label, ': eval_comp mismatch at', x, i, ' got', f%eval_comp(i,x), ' expected', fr(i)
            call fail(label//': eval_comp')
          end if
        end do
      end do
    end do
  end subroutine check

  subroutine check_x1only(label, f)
    character(*), intent(in) :: label
    class(vector_func), intent(in) :: f
    real(r8) :: fr(2), x1(1)
    integer :: i
    x1 = 2.0_r8
    call ref(2.0_r8, fr)
    if (any(abs(f%eval(x1)-fr) > 1.0e-12_r8*(1+abs(fr)))) call fail(label//': size-1 eval')
    do i = 1, 2
      if (abs(f%eval_comp(i,x1)-fr(i)) > 1.0e-12_r8*(1+abs(fr(i)))) call fail(label//': size-1 eval_comp')
    end do
  end subroutine check_x1only

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    write(*,'(2a)') 'FAIL: ', msg
  end subroutine fail

  subroutine test_ctor_default
    type(tabular_vector_func) :: f
    f = tabular_vector_func(xt, yt)
    call check('ctor default', f, 1)
    call check_x1only('ctor default', f)
  end subroutine test_ctor_default

  subroutine test_ctor_arg
    type(tabular_vector_func) :: f, g
    class(vector_func), allocatable :: h
    integer :: a
    do a = 1, 3
      f = tabular_vector_func(xt, yt, a)
      call check('ctor arg', f, a)
      g = f
      call check('ctor arg copy', g, a)
      allocate(h, source=f)
      call check('ctor arg sourced', h, a)
      deallocate(h)
    end do
    f = tabular_vector_func(xt, yt, 1)
    call check_x1only('ctor arg=1', f)
  end subroutine test_ctor_arg

  subroutine test_alloc_factory
    class(vector_func), allocatable :: f, g
    integer :: a
    call alloc_tabular_vector_func(f, xt, yt)
    call check('alloc default', f, 1)
    call check_x1only('alloc default', f)
    do a = 1, 3
      call alloc_tabular_vector_func(f, xt, yt, a)
      call check('alloc arg', f, a)
      allocate(g, source=f)
      call check('alloc arg sourced', g, a)
      deallocate(g)
    end do
  end subroutine test_alloc_factory

  subroutine test_new_factory
    class(vector_func), pointer :: f
    integer :: a
    f => new_tabular_vector_func(xt, yt)
    call check('new default', f, 1)
    call check_x1only('new default', f)
    deallocate(f)
    do a = 1, 3
      f => new_tabular_vector_func(xt, yt, a)
      call check('new arg', f, a)
      deallocate(f)
    end do
  end subroutine test_new_factory

end program test_tabular_vfunc_arg
@@EOF_UNIT@@
cat > "$SCRATCH/nml.F90" <<'@@EOF_NML@@'
program test_vfunc_namelist

  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use vfunction_namelist, only: read_vfunction_namelists
  use vector_func_class
  use vector_func_table, only: lookup_func
  implicit none

  character(512) :: infile, outfile
  integer :: lun, olun, ios, k, i, a
  class(vector_func), allocatable :: f
  real(r8) :: pts(6), x(3)

  call get_command_argument(1, infile)
  call get_command_argument(2, outfile)

  open(newunit=lun, file=trim(infile), status='old', action='read', iostat=ios)
  if (ios /= 0) error stop 3
  call read_vfunction_namelists(lun)
  close(lun)

  call lookup_func('f', f)
  if (.not.allocated(f)) error stop 4

  pts = [-1.0_r8, 0.0_r8, 0.5_r8, 1.5_r8, 2.0_r8, 5.0_r8]
  open(newunit=olun, file=trim(outfile), action='write')
  write(olun,'(a,1x,i0)') 'DIM', f%dim
  do a = 1, 3
    do k = 1, size(pts)
      x = [-7.0_r8, 70.0_r8, 700.0_r8]
      x(a) = pts(k)
      write(olun,'(a,3(1x,es24.16))',advance='no') 'X', x
      write(olun,'(*(1x,es24.16))',advance='no') f%eval(x)
      write(olun,'(a)') ''
      write(olun,'(a,3(1x,es24.16))',advance='no') 'C', x
      write(olun,'(*(1x,es24.16))',advance='no') (f%eval_comp(i,x), i=1,f%dim)
      write(olun,'(a)') ''
    end do
  end do
  close(olun)
end program test_vfunc_namelist
@@EOF_NML@@

STUBBED=parallel_communication,truchas_logging_services,parameter_list_type
python3 "$SCRATCH/resolve.py" "$SRC" "$STUBBED" vfunction_namelist tabular_vector_func_type vector_func_factories vector_func_table \
  > "$SCRATCH/order.txt" || fail "could not locate the vector-function modules"

FFLAGS=(-cpp -DNDEBUG -O1 -ffree-line-length-none -fPIC -I"$SRC/src/truchas/utilities" -I/opt/truchas-tpl/lib -J"$B" -I"$B")
OBJS=()
cd "$B"
"$FC" "${FFLAGS[@]}" -c "$SCRATCH/stubs.F90" -o stubs.o > "$SCRATCH/cc.log" 2>&1 || { cat "$SCRATCH/cc.log"; fail "stub compile failed"; }
OBJS+=(stubs.o)
i=0
while IFS= read -r f; do
  i=$((i+1))
  o=$(printf 'm%03d.o' "$i")
  if ! "$FC" "${FFLAGS[@]}" -c "$f" -o "$o" > "$SCRATCH/cc.log" 2>&1; then
    head -60 "$SCRATCH/cc.log"; fail "compile failed: ${f#$SRC/}"
  fi
  OBJS+=("$o")
done < "$SCRATCH/order.txt"

LIBS=(-L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib -lpetaca)

echo "== VFUNCTION namelist reader"
"$FC" "${FFLAGS[@]}" "$SCRATCH/nml.F90" "${OBJS[@]}" "${LIBS[@]}" -o "$B/nml" > "$SCRATCH/cc.log" 2>&1 \
  || { head -60 "$SCRATCH/cc.log"; fail "namelist test driver failed to build"; }

RUN=$SCRATCH/run
mkdir -p "$RUN"
cd "$RUN"
python3 - "$RUN" <<'@@EOF_PY1@@'
import sys, os, json
run = sys.argv[1]
xs = [0.0, 1.0, 2.0, 4.0]
def y(i, j):
    return float((i + 1) * (j + 2) + ((-1) ** (i + j)) * (j * j))
cols = [[xv] + [y(i, j) for i in range(9)] for j, xv in enumerate(xs)]
def deck(extra):
    s = "title line\n\n&VFUNCTION\n  name = 'f'\n  type = 'tabular'\n"
    for j, c in enumerate(cols):
        s += "  tabular_data(:,%d) = %s\n" % (j + 1, ", ".join(repr(v) for v in c))
    return s + extra + "/\n"
open(os.path.join(run, "dflt.inp"), "w").write(deck(""))
open(os.path.join(run, "arg1.inp"), "w").write(deck("  tabular_dim = 1\n"))
open(os.path.join(run, "arg2.inp"), "w").write(deck("  tabular_dim = 2\n"))
open(os.path.join(run, "arg3.inp"), "w").write(deck("  TABULAR_DIM = 3\n"))
json.dump({"xs": xs, "cols": cols}, open(os.path.join(run, "table.json"), "w"))
def w(name, body):
    open(os.path.join(run, name + ".inp"), "w").write("title\n\n&VFUNCTION\n  name = 'f'\n  type = 'tabular'\n" + body + "/\n")
full1 = "  tabular_data(:,1) = 0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0\n"
full2 = "  tabular_data(:,2) = 1.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0\n"
w("e_nodata", "  tabular_dim = 1\n")
w("e_onept", full1)
w("e_badorder", "  tabular_data(:,1) = 1.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0\n"
                "  tabular_data(:,2) = 0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0\n")
w("e_baddim", full1 + full2 + "  tabular_dim = 0\n")
w("e_ragged", full1 + "  tabular_data(:,2) = 1.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0\n")
@@EOF_PY1@@

for c in dflt arg1 arg2 arg3; do
  if ! (timeout 60 "$B/nml" "$c.inp" "$c.res" > "$c.log" 2>&1); then
    tail -20 "$c.log"
    fail "reading valid VFUNCTION namelist case '$c' failed"
  fi
  [[ -s $c.res ]] || { tail -20 "$c.log"; fail "no results for case $c"; }
done

python3 - "$RUN" <<'@@EOF_PY2@@' || fail "VFUNCTION namelist function values incorrect"
import sys, os, json
run = sys.argv[1]
t = json.load(open(os.path.join(run, "table.json")))
xs, cols = t["xs"], t["cols"]
def ref(v):
    if v <= xs[0]: return cols[0][1:]
    if v >= xs[-1]: return cols[-1][1:]
    for j in range(len(xs) - 1):
        if v <= xs[j + 1]:
            a, b = xs[j], xs[j + 1]
            return [((b - v) * p + (v - a) * q) / (b - a) for p, q in zip(cols[j][1:], cols[j + 1][1:])]
ok = True
for case, arg in [("dflt", 1), ("arg1", 1), ("arg2", 2), ("arg3", 3)]:
    rows = [l.split() for l in open(os.path.join(run, case + ".res")).read().split("\n") if l.strip()]
    dim = int(rows[0][1])
    if dim != 9:
        print("%s: function has %d components, expected 9" % (case, dim)); ok = False; continue
    for l in rows[1:]:
        x = [float(v) for v in l[1:4]]
        vals = [float(v) for v in l[4:]]
        exp = ref(x[arg - 1])
        if len(vals) != 9 or any(abs(a - b) > 1e-10 * (1 + abs(b)) for a, b in zip(vals, exp)):
            print("%s (%s): x=%s got %s expected %s" % (case, l[0], x, vals, exp)); ok = False
            break
sys.exit(0 if ok else 1)
@@EOF_PY2@@
echo "namelist value checks passed"

for c in e_nodata e_onept e_badorder e_baddim e_ragged; do
  if (timeout 60 "$B/nml" "$c.inp" "$c.res" > "$c.log" 2>&1); then
    fail "invalid VFUNCTION input '$c' was accepted (expected a fatal error)"
  fi
  if [[ -s $c.res ]]; then fail "invalid VFUNCTION input '$c' produced a function"; fi
done
echo "namelist error checks passed"

echo "== tabular_vector_func constructor / factories"
cd "$B"
"$FC" "${FFLAGS[@]}" "$SCRATCH/unit.F90" "${OBJS[@]}" "${LIBS[@]}" -o "$B/unit" > "$SCRATCH/cc.log" 2>&1 \
  || { head -60 "$SCRATCH/cc.log"; fail "library test driver failed to build (constructor/factory interface)"; }
cd "$RUN"
if ! timeout 60 "$B/unit" > unit.out 2>&1; then
  head -60 unit.out
  fail "tabular_vector_func library checks failed"
fi
grep -q 'ALL TESTS PASSED' unit.out || { cat unit.out; fail "library checks did not complete"; }
echo "library checks passed"

echo PASS
