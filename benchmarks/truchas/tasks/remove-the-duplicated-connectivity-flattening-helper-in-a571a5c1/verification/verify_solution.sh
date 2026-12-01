#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate source tree (workspace may be the repo root or contain truchas/)
ROOT=""
for c in "$SRC" "$SRC/truchas"; do
  if [[ -f "$c/src/truchas/exodus/exodus_mesh_type.F90" ]]; then ROOT="$c"; break; fi
done
[[ -n "$ROOT" ]] || fail "cannot find src/truchas/exodus/exodus_mesh_type.F90 under $SRC"
EMT="$ROOT/src/truchas/exodus/exodus_mesh_type.F90"
UMF="$ROOT/src/truchas/distributed_mesh/unstr_mesh_factory.F90"
[[ -f "$UMF" ]] || fail "missing $UMF"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
FFLAGS="-g -O0 -fcheck=all -ffree-line-length-none -fno-backtrace"

cd "$SCRATCH"
$FC $FFLAGS -c "$EMT" -o exodus_mesh_type.o > build.log 2>&1 || { cat build.log; fail "exodus_mesh_type.F90 does not compile"; }

cat > drv.F90 <<'FEOF'
program drv
  use exodus_mesh_type
  implicit none
  character(len=32) :: arg
  call get_command_argument(1, arg)
  select case (trim(arg))
  case ('empty');    call t_empty
  case ('nonempty'); call t_nonempty
  case ('single');   call t_single
  case default; error stop 2
  end select
contains
  subroutine t_empty
    type(exodus_mesh) :: m
    integer, allocatable :: x(:), c(:)
    call m%get_concat_elem_conn(x, c)
    if (.not.allocated(x)) error stop 'xconnect not allocated'
    if (.not.allocated(c)) error stop 'connect not allocated'
    if (size(x) /= 1) error stop 'size(xconnect) /= 1'
    if (x(1) /= 1) error stop 'xconnect(1) /= 1'
    if (size(c) /= 0) error stop 'size(connect) /= 0'
    ! call twice on fresh outputs (intent(out) reallocation)
    call m%get_concat_elem_conn(x, c)
    if (size(x) /= 1 .or. x(1) /= 1 .or. size(c) /= 0) error stop 'second call'
    print '(a)', 'OK'
  end subroutine
  subroutine t_nonempty
    type(exodus_mesh) :: m
    integer, allocatable :: x(:), c(:)
    integer :: i, j, k, n, b
    integer, allocatable :: ex(:)
    m%num_dim = 3; m%num_node = 40
    m%num_eblk = 3
    allocate(m%eblk(3))
    ! block 1: 2 hexes
    m%eblk(1)%id = 10; m%eblk(1)%elem_type = 'HEX8'
    m%eblk(1)%num_elem = 2; m%eblk(1)%num_nodes_per_elem = 8
    allocate(m%eblk(1)%connect(8,2))
    do k = 1, 2; do i = 1, 8; m%eblk(1)%connect(i,k) = 100*k + 3*i + 1; end do; end do
    ! block 2: 3 tets
    m%eblk(2)%id = 20; m%eblk(2)%elem_type = 'TETRA'
    m%eblk(2)%num_elem = 3; m%eblk(2)%num_nodes_per_elem = 4
    allocate(m%eblk(2)%connect(4,3))
    do k = 1, 3; do i = 1, 4; m%eblk(2)%connect(i,k) = 1000*k + 7*i; end do; end do
    ! block 3: 1 wedge
    m%eblk(3)%id = 30; m%eblk(3)%elem_type = 'WEDGE6'
    m%eblk(3)%num_elem = 1; m%eblk(3)%num_nodes_per_elem = 6
    allocate(m%eblk(3)%connect(6,1))
    do i = 1, 6; m%eblk(3)%connect(i,1) = 50000 + 11*i; end do
    m%num_elem = 6
    call m%get_concat_elem_conn(x, c)
    if (.not.allocated(x) .or. .not.allocated(c)) error stop 'not allocated'
    if (size(x) /= 7) error stop 'size(xconnect)'
    if (any(x /= [1, 9, 17, 21, 25, 29, 35])) error stop 'xconnect values'
    if (size(c) /= 34) error stop 'size(connect)'
    allocate(ex(34)); n = 0
    do b = 1, 3
      do k = 1, m%eblk(b)%num_elem
        do j = 1, m%eblk(b)%num_nodes_per_elem
          n = n + 1; ex(n) = m%eblk(b)%connect(j,k)
        end do
      end do
    end do
    if (any(c /= ex)) error stop 'connect values'
    print '(a)', 'OK'
  end subroutine
  subroutine t_single
    type(exodus_mesh) :: m
    integer, allocatable :: x(:), c(:)
    m%num_dim = 3; m%num_node = 4; m%num_eblk = 1; m%num_elem = 1
    allocate(m%eblk(1))
    m%eblk(1)%id = 1; m%eblk(1)%elem_type = 'TETRA'
    m%eblk(1)%num_elem = 1; m%eblk(1)%num_nodes_per_elem = 4
    allocate(m%eblk(1)%connect(4,1)); m%eblk(1)%connect(:,1) = [4, 2, 3, 1]
    call m%get_concat_elem_conn(x, c)
    if (size(x) /= 2) error stop 'size(xconnect)'
    if (any(x /= [1, 5])) error stop 'xconnect values'
    if (size(c) /= 4) error stop 'size(connect)'
    if (any(c /= [4, 2, 3, 1])) error stop 'connect values'
    print '(a)', 'OK'
  end subroutine
end program
FEOF
$FC $FFLAGS -I. drv.F90 exodus_mesh_type.o -o drv > link.log 2>&1 || { cat link.log; fail "test driver failed to compile/link against exodus_mesh_type (interface of get_concat_elem_conn changed?)"; }

for t in nonempty single empty; do
  out="$(timeout 60 ./drv $t 2>&1)"; rc=$?
  if [[ $rc -ne 0 || "$(printf '%s\n' "$out" | tail -n1 | tr -d '[:space:]')" != "OK" ]]; then
    printf '%s\n' "$out" | tail -n 5
    fail "get_concat_elem_conn test '$t' failed (rc=$rc)"
  fi
  echo "verify: get_concat_elem_conn test '$t' ok"
done

# Structural requirement: the duplicated helper in unstr_mesh_factory is removed and
# the factory uses the exodus_mesh type-bound procedure instead.
CODE="$SCRATCH/umf_code.txt"
sed -e 's/!.*$//' "$UMF" | tr 'A-Z' 'a-z' > "$CODE"
if grep -Eq '(subroutine|function)[[:space:]]+get_cell_node_connectivity\b' "$CODE"; then
  fail "unstr_mesh_factory.F90 still defines get_cell_node_connectivity"
fi
if grep -Eq '\bget_cell_node_connectivity\b' "$CODE"; then
  fail "unstr_mesh_factory.F90 still references get_cell_node_connectivity"
fi
grep -Eq '\bget_concat_elem_conn\b' "$CODE" || fail "unstr_mesh_factory.F90 does not call get_concat_elem_conn"
echo "verify: unstr_mesh_factory structural check ok"

echo PASS
exit 0
