#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no gfortran"

UTIL=""
for d in "$SRC/src/truchas/utilities" "$SRC/truchas/src/truchas/utilities"; do
  [[ -f $d/graph_type.F90 ]] && { UTIL=$d; break; }
done
[[ -n $UTIL ]] || fail "graph_type.F90 not found"
[[ -f $UTIL/integer_set_type.F90 ]] || fail "integer_set_type.F90 not found"

cd "$SCRATCH"
cat > assert_stub.f90 <<'F'
subroutine f90_assert (file, line)
  use,intrinsic :: iso_fortran_env, only: error_unit
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(error_unit,'(a,":",i0)') 'Assertion failed at '//file, line
  error stop 3
end subroutine
F

cat > driver.F90 <<'F'
program verify_graph
  use graph_type
  implicit none
  integer :: stat = 0
  integer :: seed = 12345

  call t_unmasked
  call t_all_false
  call t_all_true_edgeless
  call t_commit_case
  call t_cut_vertex
  call t_isolated
  call t_self_edge
  call t_reuse
  call t_zero_nodes
  call t_path
  call t_random

  if (stat /= 0) then
    print '(a)', 'DRIVER: FAILURES'
    error stop 1
  end if
  print '(a)', 'DRIVER: ALL OK'

contains

  subroutine bad(msg)
    character(*), intent(in) :: msg
    print '(2a)', 'FAIL: ', msg
    stat = 1
  end subroutine

  subroutine check(name, ncomp, xcomp, comp, encomp, excomp, ecomp)
    character(*), intent(in) :: name
    integer, intent(in) :: ncomp, xcomp(:), comp(:), encomp, excomp(:), ecomp(:)
    if (ncomp /= encomp) then
      call bad(name//': ncomp'); return
    end if
    if (size(xcomp) /= size(excomp)) then
      call bad(name//': xcomp size'); return
    end if
    if (any(xcomp /= excomp)) call bad(name//': xcomp values')
    if (size(comp) /= size(ecomp)) then
      call bad(name//': comp size'); return
    end if
    if (any(comp /= ecomp)) call bad(name//': comp values')
  end subroutine

  subroutine t_unmasked
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(9)
    call g%add_clique([1,3,5])
    call g%add_clique([4,6,8,9])
    call g%add_edge(2,[5,7])
    call g%add_edge(4,7)
    call g%get_components(ncomp, xcomp, comp)
    call check('unmasked', ncomp, xcomp, comp, 1, [1,10], [1,2,3,4,5,6,7,8,9])
  end subroutine

  subroutine t_all_false
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(4)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(4)
    call g%add_edge(1,[2,3,4])
    mask = .false.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('all_false', ncomp, xcomp, comp, 0, [1], [integer::])
  end subroutine

  subroutine t_all_true_edgeless
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(4)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(4)
    mask = .true.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('all_true_edgeless', ncomp, xcomp, comp, 4, [1,2,3,4,5], [1,2,3,4])
  end subroutine

  subroutine t_commit_case
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(9)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(9)
    call g%add_clique([1,3,5])
    call g%add_clique([4,6,8,9])
    call g%add_edge(2,[5,7])
    call g%add_edge(4,7)
    mask = .true.
    mask(2) = .false.
    mask(4) = .false.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('two_cliques', ncomp, xcomp, comp, 3, [1,4,7,8], [1,3,5,6,8,9,7])
    ! all true: single component
    mask = .true.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('two_cliques_all', ncomp, xcomp, comp, 1, [1,10], [1,2,3,4,5,6,7,8,9])
  end subroutine

  subroutine t_cut_vertex
    ! star around node 3 plus chain 5-6
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(7)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(7)
    call g%add_edge(3,[1,2,7,5])
    call g%add_edge(6,5)
    call g%add_edge(4,7)
    mask = .true.
    mask(3) = .false.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('cut_vertex', ncomp, xcomp, comp, 4, [1,2,3,5,7], [1,2,4,7,5,6])
  end subroutine

  subroutine t_isolated
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(5)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(5)
    call g%add_clique([1,2,3,4,5])
    mask = .false.
    mask(4) = .true.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('isolated', ncomp, xcomp, comp, 1, [1,2], [4])
    mask = .true.
    mask(4) = .false.
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('clique_minus_one', ncomp, xcomp, comp, 1, [1,5], [1,2,3,5])
  end subroutine

  subroutine t_self_edge
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(6)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(6, self_edge=.true.)
    call g%add_clique([2,5,6])
    call g%add_edge(1,1)
    call g%add_edge(3,[3,4])
    mask = [.true.,.false.,.true.,.true.,.true.,.true.]
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('self_edge', ncomp, xcomp, comp, 3, [1,2,4,6], [1,3,4,5,6])
  end subroutine

  subroutine t_reuse
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(4)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(4)
    call g%add_edge(1,4)
    allocate(xcomp(17), comp(23))
    xcomp = -1; comp = -1
    mask = [.true.,.true.,.false.,.true.]
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('reuse', ncomp, xcomp, comp, 2, [1,3,4], [1,4,2])
  end subroutine

  subroutine t_zero_nodes
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(0)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(0)
    call g%get_components(mask, ncomp, xcomp, comp)
    call check('zero_nodes', ncomp, xcomp, comp, 0, [1], [integer::])
  end subroutine

  subroutine t_path
    ! path 1-2-...-n; mask out every 10th node
    integer, parameter :: n = 500
    type(graph), allocatable :: g
    integer :: ncomp, j, k, m
    logical :: mask(n)
    integer, allocatable :: xcomp(:), comp(:), ex(:), ec(:)
    allocate(g)
    call g%init(n)
    do j = 1, n-1
      call g%add_edge(j, j+1)
    end do
    mask = .true.
    do j = 10, n, 10
      mask(j) = .false.
    end do
    call g%get_components(mask, ncomp, xcomp, comp)
    m = n/10
    allocate(ex(m+1), ec(count(mask)))
    ex(1) = 1
    do k = 1, m
      ex(k+1) = ex(k) + 9
    end do
    ec = pack([(j,j=1,n)], mask)
    call check('path', ncomp, xcomp, comp, m, ex, ec)
  end subroutine

  subroutine t_random
    ! Compare against a brute-force union-find reference on pseudo-random graphs.
    integer, parameter :: n = 60
    type(graph), allocatable :: g
    integer :: ncomp, trial, j, k, e, a, b, nc, p
    logical :: mask(n), adj(n,n)
    integer :: lab(n), minnode(n), order(n), cid(n)
    integer, allocatable :: xcomp(:), comp(:), ex(:), ec(:)
    character(16) :: name
    seed = 12345
    do trial = 1, 40
      allocate(g)
      call g%init(n)
      adj = .false.
      do e = 1, 20 + 2*trial
        a = 1 + mod(rnd(), n); b = 1 + mod(rnd(), n)
        call g%add_edge(a, b)
        adj(a,b) = .true.; adj(b,a) = .true.
      end do
      do j = 1, n
        mask(j) = mod(rnd(), 100) < 30 + trial
      end do
      call g%get_components(mask, ncomp, xcomp, comp)
      ! reference labels: lab(j) = smallest node reachable from j within mask
      do j = 1, n
        lab(j) = j
      end do
      do
        p = 0
        do j = 1, n
          if (.not.mask(j)) cycle
          do k = 1, n
            if (j /= k .and. adj(j,k) .and. mask(k)) then
              if (lab(k) < lab(j)) then
                lab(j) = lab(k); p = 1
              end if
            end if
          end do
        end do
        if (p == 0) exit
      end do
      nc = 0
      cid = 0
      do j = 1, n
        if (mask(j) .and. lab(j) == j) then
          nc = nc + 1
          minnode(nc) = j
          cid(j) = nc
        end if
      end do
      allocate(ex(nc+1), ec(count(mask)))
      ex(1) = 1
      p = 0
      do k = 1, nc
        do j = 1, n
          if (mask(j) .and. lab(j) == minnode(k)) then
            p = p + 1
            ec(p) = j
          end if
        end do
        ex(k+1) = p + 1
      end do
      write(name,'(a,i0)') 'random', trial
      call check(trim(name), ncomp, xcomp, comp, nc, ex, ec)
      deallocate(ex, ec, g)
    end do
  end subroutine

  integer function rnd()
    seed = int(mod(int(seed,8)*16807_8, 2147483647_8))
    rnd = seed
  end function

end program
F

FLAGS="-cpp -ffree-line-length-none -fno-range-check -I$UTIL"
$FC $FLAGS -c "$UTIL/integer_set_type.F90" -o integer_set_type.o > build.log 2>&1 || { cat build.log; fail "integer_set_type compile failed"; }
$FC $FLAGS -c "$UTIL/graph_type.F90" -o graph_type.o >> build.log 2>&1 || { cat build.log; fail "graph_type compile failed"; }
$FC $FLAGS -c assert_stub.f90 -o assert_stub.o >> build.log 2>&1 || { cat build.log; fail "stub compile failed"; }
$FC $FLAGS -c driver.F90 -o driver.o >> build.log 2>&1 || { cat build.log; fail "driver compile failed (masked GET_COMPONENTS interface missing or wrong?)"; }
$FC -o driver driver.o graph_type.o integer_set_type.o assert_stub.o >> build.log 2>&1 || { cat build.log; fail "link failed"; }

if command -v timeout >/dev/null 2>&1; then
  timeout 120 ./driver > run.log 2>&1; rc=$?
else
  ./driver > run.log 2>&1; rc=$?
fi
cat run.log
[[ $rc -eq 0 ]] || fail "driver exited with $rc"
grep -qx 'DRIVER: ALL OK' run.log || fail "driver did not report success"

echo PASS
exit 0
