#!/bin/bash
# Hidden verifier: PYRAMID5 support in exodus_mesh_type.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

MOD=""
for cand in "$SRC/src/truchas/exodus/exodus_mesh_type.F90" "$SRC/truchas/src/truchas/exodus/exodus_mesh_type.F90"; do
  [[ -f $cand ]] && { MOD=$cand; break; }
done
[[ -n $MOD ]] || fail "exodus_mesh_type.F90 not found under $SRC"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
command -v $FC >/dev/null 2>&1 || fail "no Fortran compiler"

cat > "$SCRATCH/test_pyr.F90" <<'FEOF'
program test_pyr
  use exodus_mesh_type
  implicit none
  type(exodus_mesh) :: mesh
  integer, pointer :: list(:), ss(:)
  integer :: nfail, e, s, k, pos, n, b, l
  integer, parameter :: TET(3,4) = reshape([1,2,4, 2,3,4, 1,4,3, 1,3,2],[3,4])
  integer, parameter :: PYR_TRI(3,4) = reshape([1,2,5, 2,3,5, 3,4,5, 4,1,5],[3,4])
  integer, parameter :: PYR_QUAD(4) = [1,4,3,2]
  integer, parameter :: HEX(4,6) = reshape([1,2,6,5, 2,3,7,6, 3,4,8,7, 1,5,8,4, 1,4,3,2, 5,6,7,8],[4,6])
  integer :: sse(9), ssf(9)

  nfail = 0

  call check_sizes('PYRAMID5', [3,3,3,3,4])
  call check_sizes('PYRAMID',  [3,3,3,3,4])
  call check_sizes('TETRA4',   [3,3,3,3])
  call check_sizes('TETRA',    [3,3,3,3])
  call check_sizes('WEDGE6',   [4,4,4,3,3])
  call check_sizes('HEX8',     [4,4,4,4,4,4])

  mesh%num_dim = 3
  mesh%num_node = 30
  mesh%num_eblk = 4
  mesh%num_elem = 7
  allocate(mesh%coord(3,30))
  mesh%coord = 0.0d0
  allocate(mesh%eblk(4))
  mesh%eblk(1)%id = 10; mesh%eblk(1)%num_elem = 2; mesh%eblk(1)%elem_type = 'TETRA4'
  allocate(mesh%eblk(1)%connect(4,2))
  mesh%eblk(1)%connect = reshape([11,4,17,2, 30,1,8,12],[4,2])
  mesh%eblk(2)%id = 20; mesh%eblk(2)%num_elem = 2; mesh%eblk(2)%elem_type = 'PYRAMID5'
  allocate(mesh%eblk(2)%connect(5,2))
  mesh%eblk(2)%connect = reshape([7,3,9,21,5, 14,22,6,19,13],[5,2])
  mesh%eblk(3)%id = 30; mesh%eblk(3)%num_elem = 2; mesh%eblk(3)%elem_type = 'PYRAMID'
  allocate(mesh%eblk(3)%connect(5,2))
  mesh%eblk(3)%connect = reshape([25,16,10,20,24, 18,26,23,15,27],[5,2])
  mesh%eblk(4)%id = 40; mesh%eblk(4)%num_elem = 1; mesh%eblk(4)%elem_type = 'HEX8'
  allocate(mesh%eblk(4)%connect(8,1))
  mesh%eblk(4)%connect = reshape([28,29,3,7,30,11,4,9],[8,1])

  do e = 1, mesh%num_elem
    call locate(e, b, l)
    do s = 1, 7
      call check_side(e, s, .false.)
      call check_side(e, s, .true.)
    end do
    list => mesh%side_node_list(e, 0)
    if (associated(list)) call fail('side 0 should give null', e, 0)
  end do

  sse = [1, 3, 3, 4, 5, 6, 6, 7, 2]
  ssf = [2, 5, 4, 1, 3, 5, 2, 6, 4]
  mesh%num_sset = 1
  allocate(mesh%sset(1))
  mesh%sset(1)%id = 1
  mesh%sset(1)%num_side = 9
  mesh%sset(1)%elem = sse
  mesh%sset(1)%face = ssf
  ss => mesh%side_set_node_list(1)
  if (.not.associated(ss)) then
    call fail('side_set_node_list returned null', 0, 0)
  else
    n = 0
    do k = 1, 9
      n = n + size(expected_cycle(sse(k), ssf(k)))
    end do
    if (size(ss) /= n) then
      call fail('side_set_node_list wrong length', size(ss), n)
    else
      pos = 0
      do k = 1, 9
        n = size(expected_cycle(sse(k), ssf(k)))
        if (.not.same_cycle(ss(pos+1:pos+n), expected_cycle(sse(k), ssf(k)))) &
            call fail('side_set_node_list wrong nodes/orientation for entry', k, 0)
        pos = pos + n
      end do
    end if
  end if

  if (nfail == 0) then
    print '(a)', 'UNITTEST-OK'
  else
    print '(a,i0)', 'UNITTEST-FAILURES: ', nfail
    stop 1
  end if

contains

  subroutine fail(msg, i, j)
    character(*), intent(in) :: msg
    integer, intent(in) :: i, j
    nfail = nfail + 1
    print '(a,2(1x,i0))', 'FAILED: '//msg, i, j
  end subroutine

  subroutine check_sizes(etype, expect)
    character(*), intent(in) :: etype
    integer, intent(in) :: expect(:)
    integer, pointer :: p(:)
    p => mesh%side_size_list(etype)
    if (.not.associated(p)) then
      call fail('side_size_list null for '//etype, 0, 0)
      return
    end if
    if (size(p) /= size(expect)) then
      call fail('side_size_list wrong size for '//etype, size(p), size(expect))
      return
    end if
    if (any(p /= expect)) call fail('side_size_list wrong values for '//etype, 0, 0)
  end subroutine

  subroutine locate(e, b, l)
    integer, intent(in) :: e
    integer, intent(out) :: b, l
    b = 1; l = e
    do while (l > mesh%eblk(b)%num_elem)
      l = l - mesh%eblk(b)%num_elem
      b = b + 1
    end do
  end subroutine

  function nsides(e) result(ns)
    integer, intent(in) :: e
    integer :: ns, b, l
    call locate(e, b, l)
    select case (mesh%eblk(b)%elem_type(1:3))
    case ('TET'); ns = 4
    case ('PYR'); ns = 5
    case ('HEX'); ns = 6
    end select
  end function

  function expected_cycle(e, s) result(c)
    integer, intent(in) :: e, s
    integer, allocatable :: c(:)
    integer :: b, l
    call locate(e, b, l)
    select case (mesh%eblk(b)%elem_type(1:3))
    case ('TET')
      c = mesh%eblk(b)%connect(TET(:,s),l)
    case ('PYR')
      if (s <= 4) then
        c = mesh%eblk(b)%connect(PYR_TRI(:,s),l)
      else
        c = mesh%eblk(b)%connect(PYR_QUAD,l)
      end if
    case ('HEX')
      c = mesh%eblk(b)%connect(HEX(:,s),l)
    end select
  end function

  function normalize(c) result(d)
    integer, intent(in) :: c(:)
    integer, allocatable :: d(:)
    d = cshift(c, shift=minloc(c,dim=1)-1)
  end function

  logical function same_cycle(a, b)
    integer, intent(in) :: a(:), b(:)
    same_cycle = .false.
    if (size(a) /= size(b)) return
    same_cycle = all(normalize(a) == normalize(b))
  end function

  subroutine check_side(e, s, rev)
    integer, intent(in) :: e, s
    logical, intent(in) :: rev
    integer, pointer :: p(:)
    integer, allocatable :: c(:)
    p => mesh%side_node_list(e, s, reverse=rev)
    if (s > nsides(e)) then
      if (associated(p)) call fail('out-of-range side should give null', e, s)
      return
    end if
    if (.not.associated(p)) then
      call fail('side_node_list returned null', e, s)
      return
    end if
    c = normalize(expected_cycle(e, s))
    if (rev) c = [c(1), c(size(c):2:-1)]
    if (size(p) /= size(c)) then
      call fail('side_node_list wrong length', e, s)
    else if (any(p /= c)) then
      call fail('side_node_list wrong nodes (reverse flag below)', e, merge(1,0,rev))
    end if
    deallocate(p)
  end subroutine

end program
FEOF

cd "$SCRATCH"
$FC -c -I"$(dirname "$MOD")" "$MOD" > build.log 2>&1 || { cat build.log; fail "module failed to compile"; }
$FC -fcheck=all test_pyr.F90 exodus_mesh_type.o -o test_pyr >> build.log 2>&1 || { cat build.log; fail "unit test failed to compile/link"; }
timeout 60 ./test_pyr > run.log 2>&1
rc=$?
cat run.log
[[ $rc -eq 0 ]] || fail "unit test exited with status $rc"
grep -qx 'UNITTEST-OK' run.log || fail "unit test did not report success"
echo PASS
