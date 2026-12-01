#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

U="$SRC/truchas/src/truchas/utilities"
[[ -d $U ]] || U="$SRC/src/truchas/utilities"
if [[ ! -f $U/graph_type.F90 || ! -f $U/integer_set_type.F90 ]]; then
  echo "graph_type.F90 / integer_set_type.F90 not found"
  echo FAIL; exit 1
fi

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran

cd "$SCRATCH"

cat > assert_stub.f90 <<'EOF'
subroutine f90_assert (file, line)
  use,intrinsic :: iso_fortran_env, only: error_unit
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(error_unit,'(a,a,a,i0)') 'Assertion failed at ', file, ':', line
  error stop 3
end subroutine f90_assert
EOF

cat > vtest.F90 <<'EOF'
program vtest
  use graph_type
  implicit none
  integer :: stat = 0
  integer(8) :: seed = 12345_8

  call t_empty
  call t_edgeless
  call t_cliques
  call t_self_edge
  call t_realloc
  call t_random
  call t_path

  if (stat /= 0) then
    write(*,'(a)') 'VTEST FAILURES'
    error stop 1
  end if
  write(*,'(a)') 'VTEST OK'

contains

  subroutine fail(msg)
    character(*), intent(in) :: msg
    write(*,'(2a)') 'FAIL: ', msg
    stat = 1
  end subroutine

  integer function rnd(m)
    integer, intent(in) :: m
    seed = modulo(seed*6364136223846793005_8 + 1442695040888963407_8, huge(seed))
    seed = iand(seed, int(z'7FFFFFFFFFFF',8))
    rnd = 1 + int(modulo(ishft(seed,-13), int(m,8)))
  end function

  !! compute expected components using union-find on an edge list
  subroutine expected(n, ne, ea, eb, ncomp, xcomp, comp)
    integer, intent(in) :: n, ne, ea(:), eb(:)
    integer, intent(out) :: ncomp
    integer, allocatable, intent(out) :: xcomp(:), comp(:)
    integer :: par(n), lab(n), root(n), j, k, ra, rb, pos
    do j = 1, n
      par(j) = j
    end do
    do k = 1, ne
      ra = find(par, ea(k)); rb = find(par, eb(k))
      if (ra /= rb) par(max(ra,rb)) = min(ra,rb)
    end do
    root = 0; ncomp = 0
    do j = 1, n
      ra = find(par, j)
      if (root(ra) == 0) then
        ncomp = ncomp + 1
        root(ra) = ncomp
      end if
      lab(j) = root(ra)
    end do
    allocate(xcomp(ncomp+1), comp(n))
    pos = 1
    do k = 1, ncomp
      xcomp(k) = pos
      do j = 1, n
        if (lab(j) == k) then
          comp(pos) = j
          pos = pos + 1
        end if
      end do
    end do
    xcomp(ncomp+1) = pos
  end subroutine

  integer function find(par, i) result(r)
    integer, intent(inout) :: par(:)
    integer, intent(in) :: i
    r = i
    do while (par(r) /= r)
      r = par(r)
    end do
  end function

  subroutine check(name, ncomp, xcomp, comp, encomp, excomp, ecomp)
    character(*), intent(in) :: name
    integer, intent(in) :: ncomp, encomp
    integer, allocatable, intent(in) :: xcomp(:), comp(:)
    integer, intent(in) :: excomp(:), ecomp(:)
    if (ncomp /= encomp) then
      call fail(name//': wrong ncomp'); return
    end if
    if (.not.allocated(xcomp)) then
      call fail(name//': xcomp not allocated'); return
    end if
    if (.not.allocated(comp)) then
      call fail(name//': comp not allocated'); return
    end if
    if (size(xcomp) /= size(excomp)) then
      call fail(name//': wrong xcomp size'); return
    end if
    if (lbound(xcomp,1) /= 1) then
      call fail(name//': xcomp lower bound not 1'); return
    end if
    if (any(xcomp /= excomp)) then
      call fail(name//': wrong xcomp values'); return
    end if
    if (size(comp) /= size(ecomp)) then
      call fail(name//': wrong comp size'); return
    end if
    if (size(comp) > 0) then
      if (lbound(comp,1) /= 1) then
        call fail(name//': comp lower bound not 1'); return
      end if
    end if
    if (any(comp /= ecomp)) then
      call fail(name//': wrong comp values'); return
    end if
  end subroutine

  subroutine t_empty
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(0)
    ncomp = -1
    call g%get_components(ncomp, xcomp, comp)
    call check('empty', ncomp, xcomp, comp, 0, [1], [integer::])
  end subroutine

  subroutine t_edgeless
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(4)
    call g%get_components(ncomp, xcomp, comp)
    call check('edgeless4', ncomp, xcomp, comp, 4, [1,2,3,4,5], [1,2,3,4])
    deallocate(g); allocate(g)
    call g%init(1)
    call g%get_components(ncomp, xcomp, comp)
    call check('single', ncomp, xcomp, comp, 1, [1,2], [1])
  end subroutine

  subroutine t_cliques
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(9)
    call g%add_clique([1,3,5])
    call g%add_clique([4,6,8,9])
    call g%get_components(ncomp, xcomp, comp)
    call check('cliques-a', ncomp, xcomp, comp, 4, [1,4,5,9,10], [1,3,5,2,4,6,8,9,7])
    call g%add_edge(2, [5,7])
    call g%add_edge(4, 7)
    call g%get_components(ncomp, xcomp, comp)
    call check('cliques-b', ncomp, xcomp, comp, 1, [1,10], [1,2,3,4,5,6,7,8,9])
    !! components whose smallest member is not visited first in edge order
    deallocate(g); allocate(g)
    call g%init(7)
    call g%add_edge(7, 2)
    call g%add_edge(6, 1)
    call g%add_edge(3, 6)
    call g%add_edge(5, 7)
    call g%get_components(ncomp, xcomp, comp)
    call check('order', ncomp, xcomp, comp, 3, [1,4,7,8], [1,3,6,2,5,7,4])
  end subroutine

  subroutine t_self_edge
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init(5, self_edge=.true.)
    call g%add_edge(3, 3)
    call g%add_edge(5, [5,1])
    call g%add_clique([2,2])
    call g%get_components(ncomp, xcomp, comp)
    call check('selfedge', ncomp, xcomp, comp, 4, [1,3,4,5,6], [1,5,2,3,4])
  end subroutine

  subroutine t_realloc
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(xcomp(17), comp(3))
    xcomp = -7; comp = -7
    allocate(g)
    call g%init(6)
    call g%add_edge(6, [4,2])
    call g%get_components(ncomp, xcomp, comp)
    call check('realloc', ncomp, xcomp, comp, 4, [1,2,5,6,7], [1,2,4,6,3,5])
  end subroutine

  subroutine t_random
    type(graph), allocatable :: g
    integer :: trial, n, ne, k, ncomp, encomp, nc, m, j
    integer, allocatable :: xcomp(:), comp(:), excomp(:), ecomp(:)
    integer, allocatable :: ea(:), eb(:), cl(:)
    character(32) :: name
    do trial = 1, 300
      n = rnd(60)
      if (mod(trial,7) == 0) n = 150 + rnd(250)
      ne = rnd(max(1, n + n/2)) - 1
      allocate(ea(ne+n*n), eb(ne+n*n))
      allocate(g)
      call g%init(n, self_edge=(mod(trial,3)==0))
      do k = 1, ne
        ea(k) = rnd(n); eb(k) = rnd(n)
        call g%add_edge(ea(k), eb(k))
      end do
      !! occasionally add a small clique
      if (mod(trial,5) == 0 .and. n >= 3) then
        m = 1 + rnd(min(n,4))
        allocate(cl(m))
        do j = 1, m
          cl(j) = rnd(n)
        end do
        call g%add_clique(cl)
        do j = 2, m
          ne = ne + 1; ea(ne) = cl(1); eb(ne) = cl(j)
        end do
        deallocate(cl)
      end if
      call expected(n, ne, ea, eb, encomp, excomp, ecomp)
      call g%get_components(ncomp, xcomp, comp)
      write(name,'(a,i0)') 'random', trial
      call check(trim(name), ncomp, xcomp, comp, encomp, excomp, ecomp)
      deallocate(g, ea, eb, excomp, ecomp)
      if (stat /= 0) return
    end do
    nc = 0
  end subroutine

  subroutine t_path
    type(graph), allocatable :: g
    integer :: ncomp, j, n
    integer, allocatable :: xcomp(:), comp(:)
    n = 1000
    allocate(g)
    call g%init(n)
    !! two interleaved paths: odd nodes and even nodes, linked from the top down
    do j = n, 3, -1
      call g%add_edge(j, j-2)
    end do
    call g%get_components(ncomp, xcomp, comp)
    call check('paths', ncomp, xcomp, comp, 2, [1, n/2+1, n+1], &
        [([(2*j-1, j=1,n/2)]), ([(2*j, j=1,n/2)])])
  end subroutine

end program vtest
EOF

echo "== compiling graph_type (standalone with integer_set_type) =="
if ! $FC -cpp -I"$U" -c assert_stub.f90 "$U/integer_set_type.F90" "$U/graph_type.F90" > compile_lib.log 2>&1; then
  cat compile_lib.log
  echo "graph_type.F90 failed to compile"
  echo FAIL; exit 1
fi
if ! $FC -cpp -I"$U" -I. -c vtest.F90 > compile_test.log 2>&1; then
  cat compile_test.log
  echo "test program failed to compile against graph_type (get_components missing or wrong interface?)"
  echo FAIL; exit 1
fi
if ! $FC assert_stub.o integer_set_type.o graph_type.o vtest.o -o vtest > link.log 2>&1; then
  cat link.log
  echo FAIL; exit 1
fi

echo "== running checks =="
ulimit -s unlimited 2>/dev/null || true
if ! timeout 120 ./vtest > run.log 2>&1; then
  cat run.log
  echo FAIL; exit 1
fi
cat run.log
if ! grep -qx 'VTEST OK' run.log; then
  echo FAIL; exit 1
fi

echo PASS
exit 0
