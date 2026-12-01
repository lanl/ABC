#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

MOD="$SRC/src/truchas/utilities/integer_set_type.F90"
[[ -f $MOD ]] || fail "missing $MOD"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran

cat > "$SCRATCH/vtest.F90" <<'FEOF'
module vtest_helpers
  use integer_set_type
  implicit none
  integer :: nfail = 0
contains
  subroutine check(cond, msg)
    logical, intent(in) :: cond
    character(*), intent(in) :: msg
    if (.not.cond) then
      nfail = nfail + 1
      write(*,'(2a)') 'CHECK FAILED: ', msg
    end if
  end subroutine
  !! begin() on an intent(in) set; collect values via the iterator
  subroutine collect(set, vals, n)
    type(integer_set), intent(in) :: set
    integer, intent(out) :: vals(:)
    integer, intent(out) :: n
    type(integer_set_iterator) :: it
    n = 0
    it = set%begin()
    do while (.not.it%at_end())
      n = n + 1
      if (n > size(vals)) exit
      vals(n) = it%value()
      call it%next
    end do
  end subroutine
  !! at_end/value on an intent(in) iterator
  logical function peek(it, v)
    type(integer_set_iterator), intent(in) :: it
    integer, intent(out) :: v
    peek = it%at_end()
    v = -999
    if (.not.peek) v = it%value()
  end function
end module

program vtest
  use integer_set_type
  use vtest_helpers
  implicit none
  type(integer_set) :: A, E, S, C(2)
  type(integer_set_iterator) :: it, it2
  integer :: vals(100), n, j, v, k
  integer, allocatable :: arr(:)
  integer :: ins(9) = [7, -3, 42, 0, 7, 15, -3, 100, 1]
  integer :: expect(7) = [-3, 0, 1, 7, 15, 42, 100]
  logical :: ae

  !! empty set
  it = E%begin()
  call check(it%at_end(), 'empty set: begin not at end')
  call it%next
  call check(it%at_end(), 'empty set: next past end not at end')
  call it%next
  call check(it%at_end(), 'empty set: repeated next not at end')
  call collect(E, vals, n)
  call check(n == 0, 'empty set: collected nonzero')

  !! default-initialized iterator is at end
  call check(it2%at_end(), 'default iterator not at end')

  !! unordered insertion with duplicates -> increasing order
  do j = 1, size(ins)
    call A%add(ins(j))
  end do
  call check(A%size() == 7, 'size wrong after add')
  call collect(A, vals, n)
  call check(n == 7, 'iterator visited wrong count')
  if (n == 7) call check(all(vals(1:7) == expect), 'iterator values not increasing/sorted')

  !! step-by-step semantics
  it = A%begin()
  do j = 1, 7
    call check(.not.it%at_end(), 'at end prematurely')
    if (it%at_end()) exit
    call check(it%value() == expect(j), 'wrong value at step')
    call check(it%value() == expect(j), 'value() not repeatable')
    ae = peek(it, v)
    call check(.not.ae .and. v == expect(j), 'intent(in) peek wrong')
    call it%next
  end do
  call check(it%at_end(), 'not at end after last element')
  call it%next
  call check(it%at_end(), 'next past end: not at end')
  call it%next
  call check(it%at_end(), 'next past end twice: not at end')

  !! independent iterators; copies are independent
  it = A%begin()
  call it%next
  call it%next
  it2 = it
  call it2%next
  call check(.not.it%at_end() .and. it%value() == expect(3), 'copy not independent (orig)')
  call check(.not.it2%at_end() .and. it2%value() == expect(4), 'copy not independent (copy)')
  it2 = A%begin()
  call check(it2%value() == expect(1), 'fresh begin not at first')
  call check(it%value() == expect(3), 'fresh begin disturbed other iterator')

  !! single-element set
  call S%add(5)
  it = S%begin()
  call check(.not.it%at_end(), 'single: at end')
  if (.not.it%at_end()) call check(it%value() == 5, 'single: value')
  call it%next
  call check(it%at_end(), 'single: not at end after next')

  !! larger set, reverse insertion
  call S%add(5)
  do k = 60, 1, -1
    call S%add(k)
  end do
  call collect(S, vals, n)
  call check(n == 60, 'large: count')
  if (n == 60) call check(all(vals(1:60) == [(k, k=1,60)]), 'large: values')

  !! elements of a set array
  call C%add(4)
  call C(2)%add(2)
  it = C(2)%begin()
  call check(it%value() == 2, 'array elem: first')
  call it%next
  call check(it%value() == 4, 'array elem: second')
  call it%next
  call check(it%at_end(), 'array elem: end')

  !! existing API still works
  arr = A
  call check(size(arr) == 7, 'assignment size')
  if (size(arr) == 7) call check(all(arr == expect), 'assignment values')
  arr = E
  call check(size(arr) == 0, 'empty assignment size')
  vals = -1
  call A%copy_to_array(vals)
  call check(all(vals(1:7) == expect) .and. vals(8) == -1, 'copy_to_array')
  call check(.not.A%is_empty() .and. E%is_empty(), 'is_empty')
  call check(all(C%size() == [1,2]), 'elemental size')

  if (nfail == 0) then
    write(*,'(a)') 'ALL CHECKS OK'
  else
    write(*,'(a,i0)') 'number of failed checks: ', nfail
    stop 1
  end if
end program
FEOF

cd "$SCRATCH"
cp "$MOD" ./integer_set_type.F90
if ! $FC -std=f2008 -fall-intrinsics -cpp -c integer_set_type.F90 -o integer_set_type.o > build1.log 2>&1; then
  if ! $FC -cpp -c integer_set_type.F90 -o integer_set_type.o > build1.log 2>&1; then
    cat build1.log; fail "module failed to compile"
  fi
fi
if ! $FC -cpp -fcheck=all -g vtest.F90 integer_set_type.o -o vtest > build2.log 2>&1; then
  cat build2.log; fail "verification program failed to compile against module"
fi
if ! timeout 60 ./vtest > run.log 2>&1; then
  cat run.log; fail "verification checks failed"
fi
cat run.log
grep -q 'ALL CHECKS OK' run.log || fail "unexpected output"

# Also run the repo's own unit test program (if present), compiled the same way
UT="$SRC/src/truchas/utilities/Test/test_integer_set_type.F90"
if [[ -f $UT ]]; then
  if $FC -cpp -c "$UT" -o ut.o -I. > build3.log 2>&1 && $FC ut.o integer_set_type.o -o ut > build4.log 2>&1; then
    timeout 60 ./ut || fail "repository unit test test_integer_set_type failed"
  else
    cat build3.log build4.log; fail "repository unit test failed to compile"
  fi
fi

echo PASS
