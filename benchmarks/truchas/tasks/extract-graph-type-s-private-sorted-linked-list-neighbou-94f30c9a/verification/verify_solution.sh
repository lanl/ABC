#!/bin/bash
# Hidden verifier: INTEGER_SET type + leak-free GRAPH type.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

ROOT=""
for c in "$SRC" "$SRC/truchas"; do
  if [[ -f "$c/src/truchas/utilities/graph_type.F90" ]]; then ROOT="$c"; break; fi
done
[[ -n "$ROOT" ]] || fail "cannot find src/truchas/utilities/graph_type.F90 under $SRC"
U="$ROOT/src/truchas/utilities"

[[ -f "$U/integer_set_type.F90" ]] || fail "missing src/truchas/utilities/integer_set_type.F90"
grep -rqs --include='*.cmake' --include='CMakeLists.txt' -E '(^|[[:space:]/])integer_set_type\.F90' "$ROOT/src/truchas" \
  || fail "integer_set_type.F90 is not registered in the Truchas CMake source lists"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
command -v valgrind >/dev/null 2>&1 || fail "valgrind not available"

cd "$SCRATCH"

cat > f90_assert_stub.F90 <<'EOF'
subroutine f90_assert (file, line)
  use,intrinsic :: iso_fortran_env, only: error_unit
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(error_unit,'(a,i0)') 'Assertion failed at '//file//':', line
  error stop 3
end subroutine
EOF

cat > test_integer_set_type.F90 <<'EOF'
program test_integer_set_type
  use integer_set_type
  implicit none
  integer :: stat = 0
  call test_add
  call test_to_array
  call test_copy_to_array
  call test_elemental
  call test_empty_assign
  call test_many
  if (stat /= 0) error stop 1
contains
  subroutine test_add
    type(integer_set) :: A
    if (.not.A%is_empty()) call write_fail ('test_add: set is not empty')
    if (A%size() /= 0) call write_fail ('test_add: size not 0')
    call A%add (3)
    if (A%is_empty()) call write_fail ('test_add: set is empty')
    if (A%size() /= 1) call write_fail ('test_add: size not 1')
    call A%add (2)
    if (A%is_empty()) call write_fail ('test_add: set is empty')
    if (A%size() /= 2) call write_fail ('test_add: size not 2')
    call A%add (5)
    if (A%size() /= 3) call write_fail ('test_add: size not 3')
    call A%add (4)
    if (A%size() /= 4) call write_fail ('test_add: size not 4')
    call A%add (4)
    if (A%size() /= 4) call write_fail ('test_add: size not 4 after duplicate')
  end subroutine
  subroutine test_to_array
    type(integer_set) :: a
    integer, allocatable :: b(:)
    call a%add (1); call a%add (2); call a%add (3)
    b = a
    if (.not.allocated(b)) then
      call write_fail ('test_to_array: not allocated'); return
    end if
    if (size(b) /= 3) then
      call write_fail ('test_to_array: unallocated, wrong size')
    else
      if (any(b /= [1, 2, 3])) call write_fail ('test_to_array: unallocated, wrong values')
    end if
    call a%add (0)
    b = a
    if (size(b) /= 4) then
      call write_fail ('test_to_array: reallocated, wrong size')
    else
      if (any(b /= [0, 1, 2, 3])) call write_fail ('test_to_array: reallocated, wrong values')
    end if
    b = -1
    b = a
    if (size(b) /= 4) then
      call write_fail ('test_to_array: allocated, wrong size')
    else
      if (any(b /= [0, 1, 2, 3])) call write_fail ('test_to_array: allocated, wrong values')
    end if
    deallocate(b); allocate(b(10)); b = -7
    b = a
    if (size(b) /= 4) then
      call write_fail ('test_to_array: oversize, wrong size')
    else
      if (any(b /= [0, 1, 2, 3])) call write_fail ('test_to_array: oversize, wrong values')
    end if
  end subroutine
  subroutine test_copy_to_array
    type(integer_set) :: a
    integer :: b(3) = -1
    call a%add (2)
    call a%add (1)
    call a%copy_to_array (b)
    if (any(b /= [1, 2, -1])) call write_fail ('test_copy_to_array: wrong values')
  end subroutine
  subroutine test_elemental
    type(integer_set) :: A(2)
    integer, allocatable :: array(:)
    if (any(.not.A%is_empty())) call write_fail ('test_elemental: not empty')
    if (any(A%size() /= 0)) call write_fail ('test_elemental: nonzero sizes')
    call A%add (1)
    call A%add ([2,3])
    if (any(A%is_empty())) call write_fail ('test_elemental: empty')
    if (any(A%size() /= [2,2])) call write_fail ('test_elemental: wrong sizes')
    array = A(1)
    if (size(array) /= 2) then
      call write_fail ('test_elemental: wrong size set 1')
    else if (any(array /= [1,2])) then
      call write_fail ('test_elemental: wrong values set 1')
    end if
    array = A(2)
    if (size(array) /= 2) then
      call write_fail ('test_elemental: wrong size set 2')
    else if (any(array /= [1,3])) then
      call write_fail ('test_elemental: wrong values set 2')
    end if
  end subroutine
  subroutine test_empty_assign
    type(integer_set) :: a
    integer, allocatable :: b(:)
    b = a
    if (.not.allocated(b)) then
      call write_fail ('test_empty_assign: not allocated')
    else if (size(b) /= 0) then
      call write_fail ('test_empty_assign: wrong size')
    end if
    deallocate(b); allocate(b(5)); b = 9
    b = a
    if (size(b) /= 0) call write_fail ('test_empty_assign: realloc wrong size')
  end subroutine
  subroutine test_many
    type(integer_set) :: a
    integer, allocatable :: b(:)
    integer :: j, v, ref(-50:50)
    logical :: seen(-50:50)
    seen = .false.
    v = 17
    do j = 1, 400
      v = mod(v*37 + 11, 101)
      call a%add (v - 50)
      seen(v-50) = .true.
    end do
    call a%add (-1000); call a%add (1000); call a%add (-1000)
    b = a
    if (size(b) /= count(seen) + 2 .or. a%size() /= count(seen) + 2) then
      call write_fail ('test_many: wrong size')
    else
      if (b(1) /= -1000 .or. b(size(b)) /= 1000) call write_fail ('test_many: wrong extremes')
      v = 1
      do j = -50, 50
        if (seen(j)) then
          v = v + 1
          if (b(v) /= j) call write_fail ('test_many: wrong value/order')
        end if
      end do
    end if
  end subroutine
  subroutine write_fail (errmsg)
    use,intrinsic :: iso_fortran_env, only: error_unit
    character(*), intent(in) :: errmsg
    stat = 1
    write(error_unit,'(a)') errmsg
  end subroutine
end program
EOF

cat > test_graph_type.F90 <<'EOF'
program test_graph_module
  use graph_type
  implicit none
  integer :: stat = 0
  call test_0_nodes
  call test_basic
  call test_basic_self
  call test_directed
  call test_reinit
  call test1
  if (stat /= 0) error stop 1
contains
  subroutine test_0_nodes
    type(graph) :: g
    integer, allocatable :: xadj(:), adjncy(:)
    call g%init (0)
    call g%get_adjacency (xadj, adjncy)
    if (allocated(xadj)) then
      if (size(xadj) /= 1) then
        call write_fail ('test_0_nodes: wrong xadj size')
      else if (xadj(1) /= 1) then
        call write_fail ('test_0_nodes: wrong xadj value')
      end if
    else
      call write_fail ('test_0_nodes: xadj not allocated')
    end if
    if (allocated(adjncy)) then
      if (size(adjncy) /= 0) call write_fail ('test_0_nodes: wrong adjncy size')
    else
      call write_fail ('test_0_nodes: adjncy not allocated')
    end if
  end subroutine
  subroutine check (name, xadj, adjncy, xref, aref)
    character(*), intent(in) :: name
    integer, intent(in) :: xadj(:), adjncy(:), xref(:), aref(:)
    if (size(xadj) /= size(xref)) then
      call write_fail (name//': xadj wrong size')
    else if (any(xadj /= xref)) then
      call write_fail (name//': xadj wrong values')
    end if
    if (size(adjncy) /= size(aref)) then
      call write_fail (name//': adjncy wrong size')
    else if (any(adjncy /= aref)) then
      call write_fail (name//': adjncy wrong values')
    end if
  end subroutine
  subroutine test_basic
    type(graph), allocatable :: g
    integer, allocatable :: xadj(:), adjncy(:)
    allocate(g)
    call g%init (3)
    call g%get_adjacency (xadj, adjncy)
    call check ('test_basic/empty', xadj, adjncy, [1,1,1,1], [integer::])
    call g%add_clique ([3,2,1])
    call g%add_edge (1, [1,2,3])
    call g%add_edge (2, 3)
    call g%get_adjacency (xadj, adjncy)
    call check ('test_basic', xadj, adjncy, [1,3,5,7], [2,3,1,3,1,2])
    deallocate(g)
  end subroutine
  subroutine test_basic_self
    type(graph), allocatable :: g
    integer, allocatable :: xadj(:), adjncy(:)
    allocate(g)
    call g%init (3, self_edge=.true.)
    call g%get_adjacency (xadj, adjncy)
    call check ('test_basic_self/empty', xadj, adjncy, [1,1,1,1], [integer::])
    call g%add_clique ([3,2])
    call g%add_edge (1, [2,3])
    call g%add_edge (2, 3)
    call g%get_adjacency (xadj, adjncy)
    call check ('test_basic_self', xadj, adjncy, [1,3,6,9], [2,3,1,2,3,1,2,3])
  end subroutine
  subroutine test_directed
    type(graph) :: g
    integer, allocatable :: xadj(:), adjncy(:)
    call g%init (4, directed=.true.)
    call g%add_edge (4, [3,1,4])
    call g%add_edge (2, 1)
    call g%add_edge (2, 1)
    call g%add_clique ([3,2])
    call g%get_adjacency (xadj, adjncy)
    call check ('test_directed', xadj, adjncy, [1,1,3,4,6], [1,3,2,1,3])
  end subroutine
  subroutine test_reinit
    type(graph) :: g
    integer, allocatable :: xadj(:), adjncy(:)
    call g%init (5)
    call g%add_clique ([1,2,3,4,5])
    call g%init (4)
    call g%add_clique ([4,1,3])
    call g%get_adjacency (xadj, adjncy)
    call check ('test_reinit', xadj, adjncy, [1,3,3,5,7], [3,4,1,4,1,3])
  end subroutine
  subroutine test1
    type(graph) :: g
    call g%init (3)
    call g%add_clique ([1, 2, 3])
  end subroutine
  subroutine write_fail (errmsg)
    use,intrinsic :: iso_fortran_env, only: error_unit
    character(*), intent(in) :: errmsg
    stat = 1
    write(error_unit,'(a)') errmsg
  end subroutine
end program
EOF

cat > test_leaks.F90 <<'EOF'
module leak_drivers
  use graph_type
  use integer_set_type
  implicit none
contains
  subroutine scalar_scope
    integer :: i
    do i = 1, 5
      block
        type(integer_set) :: q
        call q%add (i); call q%add (i+3); call q%add (-i)
      end block
    end do
  end subroutine
  subroutine array_local
    type(integer_set) :: r(4)
    call r%add (5); call r%add (3); call r%add ([9,8,7,6])
  end subroutine
  subroutine alloc_array
    type(integer_set), allocatable :: s(:)
    allocate(s(3)); call s%add (7); call s%add ([1,2,3]); deallocate(s)
    allocate(s(2)); call s%add ([4,4])
  end subroutine
  subroutine pointer_scalar
    type(integer_set), pointer :: p
    allocate(p); call p%add (1); call p%add (2); call p%add (0); deallocate(p)
  end subroutine
  subroutine graph_alloc
    type(graph), allocatable :: g
    allocate(g); call g%init (6); call g%add_clique ([6,1,3,2]); call g%add_edge (4,[5,1])
    deallocate(g)
  end subroutine
  subroutine graph_local
    type(graph) :: g
    integer, allocatable :: xadj(:), adjncy(:)
    call g%init (5, self_edge=.true.)
    call g%add_clique ([1,2,3,4,5])
    call g%get_adjacency (xadj, adjncy)
    call g%init (3)
    call g%add_clique ([1,2,3])
  end subroutine
end module
program test_leaks
  use leak_drivers
  call scalar_scope
  call array_local
  call alloc_array
  call pointer_scalar
  call graph_alloc
  call graph_local
end program
EOF

FFLAGS="-g -O0 -cpp -ffree-line-length-none -I$U"
$FC $FFLAGS -c f90_assert_stub.F90 > build.log 2>&1 || { cat build.log; fail "stub compile failed"; }
$FC $FFLAGS -c "$U/integer_set_type.F90" >> build.log 2>&1 || { cat build.log; fail "integer_set_type.F90 failed to compile"; }
$FC $FFLAGS -c "$U/graph_type.F90" >> build.log 2>&1 || { cat build.log; fail "graph_type.F90 failed to compile"; }
OBJS="f90_assert_stub.o integer_set_type.o graph_type.o"
for t in test_integer_set_type test_graph_type test_leaks; do
  $FC $FFLAGS $t.F90 $OBJS -o $t >> build.log 2>&1 || { cat build.log; fail "$t failed to compile/link"; }
done

for t in test_integer_set_type test_graph_type; do
  if ! ./$t; then fail "$t reported failures"; fi
  echo "verify: $t values OK"
done

VG="valgrind -q --leak-check=full --show-leak-kinds=definite,indirect --errors-for-leak-kinds=definite,indirect --error-exitcode=97"
for t in test_integer_set_type test_graph_type test_leaks; do
  if ! $VG ./$t > vg_$t.log 2>&1; then
    tail -40 vg_$t.log
    fail "$t: memory errors or leaks detected under valgrind"
  fi
  echo "verify: $t leak-free"
done

echo PASS
