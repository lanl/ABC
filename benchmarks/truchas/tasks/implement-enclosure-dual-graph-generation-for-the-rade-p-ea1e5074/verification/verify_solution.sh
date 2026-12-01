#!/bin/bash
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no gfortran available"

if [[ ! -d "$SRC/src/truchas" && -d "$SRC/truchas/src/truchas" ]]; then SRC="$SRC/truchas"; fi
[[ -d "$SRC/src" ]] || fail "no src directory in $SRC"

# ---------------------------------------------------------------------------
# Locate Fortran sources defining each module (outside of test dirs/packages)
# ---------------------------------------------------------------------------
INDEX="$SCRATCH/modindex.txt"
: > "$INDEX"
while IFS= read -r -d '' f; do
  grep -ioE '^[[:space:]]*module[[:space:]]+[a-z_][a-z_0-9]*[[:space:]]*(!.*)?$' "$f" 2>/dev/null \
    | awk '{print tolower($2)}' | sed 's/!.*//' | while read -r m; do
        [[ "$m" == "procedure" ]] && continue
        printf '%s %s\n' "$m" "$f"
      done >> "$INDEX"
done < <(find "$SRC/src" -type f \( -name '*.F90' -o -name '*.f90' \) \
           -not -path '*/test/*' -not -path '*/Test/*' -not -path '*/unit_test*' -print0 | sort -z)

find_mod() {
  # prefer files under src/tools/RadE, then src/truchas
  local m="$1" hits
  hits=$(awk -v m="$m" '$1==m{print $2}' "$INDEX")
  [[ -z "$hits" ]] && return 1
  local h
  for h in $hits; do [[ "$h" == *"/src/tools/RadE/"* ]] && { echo "$h"; return 0; }; done
  for h in $hits; do [[ "$h" == *"/src/truchas/"* ]] && { echo "$h"; return 0; }; done
  echo "$hits" | head -n1
}

INTRINSIC=" iso_fortran_env iso_c_binding ieee_arithmetic ieee_exceptions ieee_features omp_lib mpi mpi_f08 f90_unix "

declare -A FILESET=()
QUEUE=(edge_hash_type edge_neighbor_table_type patching_tools cell_topology)
declare -A SEEN=()
while ((${#QUEUE[@]})); do
  m="${QUEUE[0]}"; QUEUE=("${QUEUE[@]:1}")
  [[ -n "${SEEN[$m]:-}" ]] && continue
  SEEN[$m]=1
  [[ "$INTRINSIC" == *" $m "* ]] && continue
  f=$(find_mod "$m") || fail "cannot find source for module '$m'"
  [[ -n "${FILESET[$f]:-}" ]] && continue
  FILESET[$f]=1
  for u in $(grep -ioE '^[[:space:]]*use([[:space:]]*,[[:space:]]*(non_)?intrinsic)?([[:space:]]*::)?[[:space:]]*[a-z_][a-z_0-9]*' "$f" \
             | sed -E 's/^[[:space:]]*use([[:space:]]*,[[:space:]]*(non_)?intrinsic)?([[:space:]]*::)?[[:space:]]*//I' | tr 'A-Z' 'a-z' | sort -u); do
    QUEUE+=("$u")
  done
done

# ---------------------------------------------------------------------------
# Preprocess and compile (iterate until dependency order resolves)
# ---------------------------------------------------------------------------
OBJ="$SCRATCH/obj"; mkdir -p "$OBJ"
INC=(-I"$SRC/src/tools/RadE" -I"$SRC/src/truchas/utilities")
FFLAGS=(-O0 -g -ffree-line-length-none -fallow-invalid-boz -fno-range-check -w -J"$OBJ" -I"$OBJ")

PENDING=()
for f in "${!FILESET[@]}"; do
  b=$(basename "$f"); b="${b%.*}"
  pp="$SCRATCH/pp_${b}_$(echo "$f" | md5sum | cut -c1-8).f90"
  cpp -traditional-cpp -P -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DUSE_MPI \
      -I"$(dirname "$f")" "${INC[@]}" "$f" > "$pp" 2>"$SCRATCH/cpp.err" \
      || { cat "$SCRATCH/cpp.err"; fail "preprocessing failed: $f"; }
  PENDING+=("$pp")
done

while ((${#PENDING[@]})); do
  NEXT=(); progress=0
  for pp in "${PENDING[@]}"; do
    if (cd "$OBJ" && "$FC" "${FFLAGS[@]}" -c "$pp" -o "$OBJ/$(basename "$pp" .f90).o") >"$SCRATCH/last.err" 2>&1; then
      progress=1
    else
      NEXT+=("$pp")
    fi
  done
  if ((progress == 0)); then
    for pp in "${NEXT[@]}"; do echo "== $pp"; (cd "$OBJ" && "$FC" "${FFLAGS[@]}" -c "$pp" -o /dev/null) 2>&1 | head -30; done
    fail "could not compile the required modules"
  fi
  PENDING=("${NEXT[@]+"${NEXT[@]}"}")
  ((${#NEXT[@]})) || break
done

cat > "$SCRATCH/stubs.f90" <<'EOF'
subroutine f90_assert (file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'Assertion failed at ', file, ':', line
  error stop 2
end subroutine f90_assert
EOF
"$FC" -c "$SCRATCH/stubs.f90" -o "$OBJ/zz_stubs.o" || fail "stub compile failed"

cat > "$SCRATCH/test_dual_graph.F90" <<'EOF'
program test_dual_graph

  use,intrinsic :: iso_fortran_env, only: int32, r8 => real64
  use cell_topology, only: get_edge_nodes
  use edge_hash_type, only: edge_hash
  use edge_neighbor_table_type, only: edge_neighbor_table, edge_neighbor
  use patching_tools, only: get_face_neighbor_array, get_connected_faces
  implicit none

  integer :: nfail = 0
  real(r8), parameter :: PI = 3.1415926535897932_r8, DEG = PI/180.0_r8

  call test_edge_nodes
  call test_hash
  call test_quad_patch
  call test_mixed_patch
  call test_cube
  call test_fold
  call test_nonmanifold
  call test_large

  if (nfail == 0) then
    write(*,'(a)') 'ALL-TESTS-OK'
  else
    write(*,'(a,i0)') 'NUMBER-OF-FAILURES ', nfail
    error stop 1
  end if

contains

  subroutine check(cond, label)
    logical, intent(in) :: cond
    character(*), intent(in) :: label
    if (.not.cond) then
      nfail = nfail + 1
      write(*,'(2a)') 'CHECK FAILED: ', label
    end if
  end subroutine

  subroutine test_edge_nodes
    integer, allocatable :: e(:)
    integer :: f(4) = [7, 3, 9, 4], t(3) = [5, 2, 8]
    call get_edge_nodes(f, 1, e)
    call check(size(e)==2 .and. all(e==[7,3]), 'edge_nodes quad 1')
    call get_edge_nodes(f, 3, e)
    call check(size(e)==2 .and. all(e==[9,4]), 'edge_nodes quad 3')
    call get_edge_nodes(f, 4, e)
    call check(size(e)==2 .and. all(e==[4,7]), 'edge_nodes quad 4 (wrap)')
    call get_edge_nodes(f, 4, e, reverse=.true.)
    call check(size(e)==2 .and. all(e==[7,4]), 'edge_nodes quad 4 reverse')
    call get_edge_nodes(f, 2, e, reverse=.false.)
    call check(size(e)==2 .and. all(e==[3,9]), 'edge_nodes reverse=false')
    call get_edge_nodes(t, 3, e, normalize=.true.)
    call check(size(e)==2 .and. all(e==[8,5]), 'edge_nodes tri 3 normalize')
    call get_edge_nodes(t, 2, e, normalize=.true., reverse=.true.)
    call check(size(e)==2 .and. all(e==[8,2]), 'edge_nodes tri 2 normalize+reverse')
  end subroutine

  subroutine test_hash
    type(edge_hash) :: h
    integer(int32) :: n, n0, a, b, h1, h2, i
    integer(int32) :: inputs(6) = [1, 5, 8, 100, 1000, 4097]
    logical, allocatable :: used(:)
    integer :: j
    do j = 1, size(inputs)
      n0 = inputs(j)
      n = n0
      call h%init(n)
      call check(n >= n0 .and. n <= 2*n0 .and. popcnt(n) == 1, 'hash init power of 2')
    end do
    n = 1000
    call h%init(n)
    allocate(used(0:n-1))
    used = .false.
    do i = 1, 4*n
      a = mod(i*7919, 50000) + 1
      b = a + 1 + mod(i, 13)
      call h%hash([a,b], h1)
      call h%hash([b,a], h2)
      if (h1 /= h2) then
        call check(.false., 'hash permutation invariance'); exit
      end if
      if (h1 < 0 .or. h1 > n-1) then
        call check(.false., 'hash range'); exit
      end if
      used(h1) = .true.
    end do
    call check(count(used) >= n/4, 'hash spread')
  end subroutine

  !! Brute-force reference dual graph. CLS(k) = neighbor face (>0), 0 boundary
  !! or culled, -1 bad topology; BADKEY(:,k) is the sorted node pair of bad edge.
  subroutine brute(xface, fnode, cls, badkey, normals, max_angle)
    integer, intent(in) :: xface(:), fnode(:)
    integer, allocatable, intent(out) :: cls(:), badkey(:,:)
    real(r8), intent(in), optional :: normals(:,:), max_angle
    integer :: nface, j, k, jj, kk, a, b, c, d, nmatch, partner
    real(r8) :: ang
    nface = size(xface)-1
    allocate(cls(xface(nface+1)-1), badkey(2,xface(nface+1)-1))
    cls = 0; badkey = 0
    do j = 1, nface
      do k = xface(j), xface(j+1)-1
        a = fnode(k); b = fnode(merge(xface(j), k+1, k == xface(j+1)-1))
        nmatch = 0; partner = 0
        do jj = 1, nface
          if (jj == j) cycle
          do kk = xface(jj), xface(jj+1)-1
            c = fnode(kk); d = fnode(merge(xface(jj), kk+1, kk == xface(jj+1)-1))
            if (c == b .and. d == a) then
              nmatch = nmatch + 1; partner = jj
            else if (c == a .and. d == b) then
              nmatch = nmatch + 1; partner = -1
            end if
          end do
        end do
        if (nmatch == 1 .and. partner > 0) then
          cls(k) = partner
          if (present(max_angle)) then
            ang = acos(min(1.0_r8, max(-1.0_r8, dot_product(normals(:,j), normals(:,partner)))))
            if (ang >= max_angle) cls(k) = 0
          end if
        else if (nmatch > 0) then
          cls(k) = -1
          badkey(:,k) = [min(a,b), max(a,b)]
        end if
      end do
    end do
  end subroutine

  subroutine check_dual(label, xface, fnode, normals, max_angle)
    character(*), intent(in) :: label
    integer, intent(in) :: xface(:), fnode(:)
    real(r8), intent(in), optional :: normals(:,:), max_angle
    integer, allocatable :: xfnhbr(:), fnhbr(:), cls(:), badkey(:,:)
    integer :: stat, nface, k, kk
    logical :: ok
    nface = size(xface)-1
    if (present(max_angle)) then
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat, normals=normals, max_angle=max_angle)
    else
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat)
    end if
    call brute(xface, fnode, cls, badkey, normals, max_angle)
    call check(allocated(xfnhbr) .and. allocated(fnhbr), label//': allocated')
    if (.not.(allocated(xfnhbr) .and. allocated(fnhbr))) return
    call check(size(xfnhbr) == nface+1, label//': size(xfnhbr)')
    if (size(xfnhbr) /= nface+1) return
    call check(all(xfnhbr == xface), label//': xfnhbr values')
    call check(size(fnhbr) == size(cls), label//': size(fnhbr)')
    if (size(fnhbr) /= size(cls)) return
    ok = .true.
    do k = 1, size(cls)
      if (cls(k) >= 0) then
        if (fnhbr(k) /= cls(k)) ok = .false.
      else
        if (fnhbr(k) >= 0) ok = .false.
      end if
    end do
    call check(ok, label//': fnhbr values')
    !! bad-edge tags: equal iff same edge
    ok = .true.
    do k = 1, size(cls)
      if (cls(k) >= 0) cycle
      do kk = 1, size(cls)
        if (cls(kk) >= 0) cycle
        if (all(badkey(:,k) == badkey(:,kk)) .neqv. (fnhbr(k) == fnhbr(kk))) ok = .false.
      end do
    end do
    call check(ok, label//': bad-edge tags')
    if (any(cls < 0)) then
      call check(stat /= 0, label//': stat nonzero for bad topology')
    else
      call check(stat == 0, label//': stat zero for good topology')
    end if
  end subroutine

  subroutine check_fnhbr(label, xface, fnode, expected, expect_stat_zero, normals, max_angle)
    character(*), intent(in) :: label
    integer, intent(in) :: xface(:), fnode(:), expected(:)
    logical, intent(in) :: expect_stat_zero
    real(r8), intent(in), optional :: normals(:,:), max_angle
    integer, allocatable :: xfnhbr(:), fnhbr(:)
    integer :: stat
    if (present(max_angle)) then
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat, normals=normals, max_angle=max_angle)
    else
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat)
    end if
    call check(allocated(fnhbr), label//': explicit allocated')
    if (.not.allocated(fnhbr)) return
    call check(size(fnhbr) == size(expected), label//': explicit size')
    if (size(fnhbr) /= size(expected)) return
    call check(all(fnhbr == expected), label//': explicit values')
    call check((stat == 0) .eqv. expect_stat_zero, label//': explicit stat')
  end subroutine

  !! COMPID(j) is the expected component label of face j (arbitrary labels)
  subroutine check_comps(label, xface, fnode, compid, normals, max_angle)
    character(*), intent(in) :: label
    integer, intent(in) :: xface(:), fnode(:), compid(:)
    real(r8), intent(in), optional :: normals(:,:), max_angle
    integer, allocatable :: xfnhbr(:), fnhbr(:), xcomp(:), comp(:)
    integer :: stat, ncomp, nface, n, i, j, ncexp
    integer, allocatable :: got(:)
    logical :: ok
    nface = size(xface)-1
    if (present(max_angle)) then
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat, normals=normals, max_angle=max_angle)
    else
      call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat)
    end if
    call get_connected_faces(nface, xfnhbr, fnhbr, ncomp, xcomp, comp)
    ncexp = 0
    do j = 1, nface
      if (all(compid(:j-1) /= compid(j))) ncexp = ncexp + 1
    end do
    call check(ncomp == ncexp, label//': ncomp')
    if (ncomp /= ncexp) return
    call check(allocated(xcomp) .and. allocated(comp), label//': comp allocated')
    if (.not.(allocated(xcomp) .and. allocated(comp))) return
    call check(size(xcomp) == ncomp+1 .and. size(comp) == nface, label//': comp sizes')
    if (size(xcomp) /= ncomp+1 .or. size(comp) /= nface) return
    ok = xcomp(1) == 1 .and. xcomp(ncomp+1) == nface+1
    do n = 1, ncomp
      if (xcomp(n+1) <= xcomp(n)) ok = .false.
    end do
    call check(ok, label//': xcomp structure')
    if (.not.ok) return
    allocate(got(nface))
    got = 0
    ok = all(comp >= 1 .and. comp <= nface)
    if (ok) then
      do n = 1, ncomp
        do i = xcomp(n), xcomp(n+1)-1
          if (got(comp(i)) /= 0) ok = .false.
          got(comp(i)) = n
        end do
      end do
    end if
    call check(ok .and. all(got > 0), label//': comp is a permutation')
    if (.not.(ok .and. all(got > 0))) return
    ok = .true.
    do i = 1, nface
      do j = 1, nface
        if ((got(i) == got(j)) .neqv. (compid(i) == compid(j))) ok = .false.
      end do
    end do
    call check(ok, label//': component membership')
  end subroutine

  subroutine test_quad_patch
    integer :: xface(5) = [1,5,9,13,17]
    integer :: fnode(16) = [1,2,5,4, 2,3,6,5, 4,5,8,7, 5,6,9,8]
    call check_fnhbr('quad2x2', xface, fnode, [0,2,3,0, 0,0,4,1, 1,4,0,0, 2,0,0,3], .true.)
    call check_dual('quad2x2', xface, fnode)
    call check_comps('quad2x2', xface, fnode, [1,1,1,1])
  end subroutine

  subroutine test_mixed_patch
    integer :: xface(5) = [1,5,8,11,14]
    integer :: fnode(13) = [1,2,3,4, 7,8,9, 2,5,3, 3,5,6]
    type(edge_neighbor_table) :: tab
    type(edge_neighbor), allocatable :: nb(:)
    call check_fnhbr('mixed', xface, fnode, [0,3,0,0, 0,0,0, 0,4,1, 3,0,0], .true.)
    call check_dual('mixed', xface, fnode)
    call check_comps('mixed', xface, fnode, [1,2,1,1])
    call tab%init(xface, fnode)
    call tab%get_neighbors([3,5], nb)
    call check(nbset(nb, [3,9,-1, 4,11,1]), 'table [3,5]')
    call tab%get_neighbors([5,3], nb)
    call check(nbset(nb, [3,9,1, 4,11,-1]), 'table [5,3]')
    call tab%get_neighbors([2,3], nb)
    call check(nbset(nb, [1,2,1, 3,10,-1]), 'table [2,3]')
    call tab%get_neighbors([9,7], nb)
    call check(nbset(nb, [2,7,1]), 'table [9,7]')
    call tab%get_neighbors([1,9], nb)
    call check(nbset(nb, [integer::]), 'table [1,9] empty')
    call tab%get_neighbors([2,4], nb)
    call check(nbset(nb, [integer::]), 'table [2,4] empty')
  end subroutine

  logical function nbset(nb, exp) result(ok)
    type(edge_neighbor), allocatable, intent(in) :: nb(:)
    integer, intent(in) :: exp(:)
    integer :: i, m, n
    logical, allocatable :: hit(:)
    n = size(exp)/3
    ok = (n == 0)
    if (.not.allocated(nb)) return
    ok = .false.
    if (size(nb) /= n) return
    allocate(hit(n))
    hit = .false.
    do i = 1, size(nb)
      do m = 1, n
        if (nb(i)%j == exp(3*m-2) .and. nb(i)%k == exp(3*m-1) .and. nb(i)%p == exp(3*m)) hit(m) = .true.
      end do
    end do
    ok = all(hit)
  end function

  subroutine test_cube
    integer :: xface(7) = [1,5,9,13,17,21,25]
    integer :: fnode(24) = [1,2,6,5, 2,3,7,6, 3,4,8,7, 1,5,8,4, 1,4,3,2, 5,6,7,8]
    real(r8) :: nrm(3,6)
    nrm(:,1) = [0,-1,0]; nrm(:,2) = [1,0,0]; nrm(:,3) = [0,1,0]
    nrm(:,4) = [-1,0,0]; nrm(:,5) = [0,0,-1]; nrm(:,6) = [0,0,1]
    call check_fnhbr('cube', xface, fnode, [5,2,6,4, 5,3,6,1, 5,4,6,2, 1,6,3,5, 4,3,2,1, 1,2,3,4], .true.)
    call check_dual('cube', xface, fnode)
    call check_comps('cube', xface, fnode, [1,1,1,1,1,1])
    call check_fnhbr('cube culled', xface, fnode, spread(0,1,24), .true., nrm, 80*DEG)
    call check_comps('cube culled', xface, fnode, [1,2,3,4,5,6], nrm, 80*DEG)
    call check_fnhbr('cube 100deg', xface, fnode, [5,2,6,4, 5,3,6,1, 5,4,6,2, 1,6,3,5, 4,3,2,1, 1,2,3,4], .true., nrm, 100*DEG)
    call check_comps('cube 100deg', xface, fnode, [1,1,1,1,1,1], nrm, 100*DEG)
  end subroutine

  subroutine test_fold
    !! f1 flat (normal +z); f2 folded 60 deg along edge 2-3; f3 flat beyond f1 on the other side
    integer :: xface(4) = [1,5,9,13]
    integer :: fnode(12) = [1,2,3,4, 2,5,6,3, 7,1,4,8]
    real(r8) :: nrm(3,3)
    nrm(:,1) = [0.0_r8, 0.0_r8, 1.0_r8]
    nrm(:,2) = [-sin(60*DEG), 0.0_r8, cos(60*DEG)]
    nrm(:,3) = [sin(20*DEG), 0.0_r8, cos(20*DEG)]
    call check_fnhbr('fold none', xface, fnode, [0,2,0,3, 0,0,0,1, 0,1,0,0], .true.)
    call check_fnhbr('fold 45', xface, fnode, [0,0,0,3, 0,0,0,0, 0,1,0,0], .true., nrm, 45*DEG)
    call check_fnhbr('fold 15', xface, fnode, spread(0,1,12), .true., nrm, 15*DEG)
    call check_fnhbr('fold 75', xface, fnode, [0,2,0,3, 0,0,0,1, 0,1,0,0], .true., nrm, 75*DEG)
    call check_comps('fold 45', xface, fnode, [1,2,1], nrm, 45*DEG)
    call check_comps('fold none', xface, fnode, [1,1,1])
    call check_dual('fold 45', xface, fnode, nrm, 45*DEG)
  end subroutine

  subroutine test_nonmanifold
    integer :: xface(7) = [1,5,9,13,17,21,25]
    integer :: fnode(24) = [1,2,3,4, 3,2,5,6, 3,2,7,8, 9,10,11,12, 9,10,13,14, 11,10,15,16]
    integer, allocatable :: xfnhbr(:), fnhbr(:)
    integer :: stat
    call get_face_neighbor_array(xface, fnode, xfnhbr, fnhbr, stat)
    call check(stat /= 0, 'nonmanifold stat')
    call check(size(fnhbr) == 24, 'nonmanifold size')
    if (size(fnhbr) /= 24) return
    call check(fnhbr(2) < 0 .and. fnhbr(5) == fnhbr(2) .and. fnhbr(9) == fnhbr(2), 'nonmanifold 3-face edge tags')
    call check(fnhbr(13) < 0 .and. fnhbr(17) == fnhbr(13) .and. fnhbr(13) /= fnhbr(2), 'nonmanifold orientation tags')
    call check(fnhbr(14) == 6 .and. fnhbr(21) == 4, 'nonmanifold good pair')
    call check(count(fnhbr == 0) == 17, 'nonmanifold zero count')
    call check_dual('nonmanifold', xface, fnode)
    call check_comps('nonmanifold', xface, fnode, [1,2,3,4,5,4])
  end subroutine

  subroutine test_large
    integer, parameter :: N = 40
    integer, allocatable :: xface(:), fnode(:), perm(:), compid(:)
    real(r8), allocatable :: nrm(:,:)
    integer :: i, j, nf, p, a, b, c, d, nnode
    real(r8) :: t
    nnode = (N+1)**2
    allocate(perm(nnode))
    do i = 1, nnode
      perm(i) = mod(i*7919, nnode+1)
    end do
    !! scrambled node numbering (7919 coprime with nnode+1=1682? check uniqueness)
    allocate(xface(2*N*N+1), fnode(8*N*N))
    nf = 0; p = 1
    do j = 1, N
      do i = 1, N
        a = perm(i + (N+1)*(j-1)); b = perm(i+1 + (N+1)*(j-1))
        c = perm(i+1 + (N+1)*j);   d = perm(i + (N+1)*j)
        if (mod(i+2*j, 5) == 0) then
          nf = nf+1; xface(nf) = p; fnode(p:p+2) = [a,b,c]; p = p+3
          nf = nf+1; xface(nf) = p; fnode(p:p+2) = [a,c,d]; p = p+3
        else if (mod(i*j, 37) == 3) then
          nf = nf+1; xface(nf) = p; fnode(p:p+3) = [a,d,c,b]; p = p+4  ! flipped
        else if (mod(i+j, 23) == 7 .and. i < N/2) then
          cycle  ! hole
        else
          nf = nf+1; xface(nf) = p; fnode(p:p+3) = [b,c,d,a]; p = p+4
        end if
      end do
    end do
    xface(nf+1) = p
    allocate(nrm(3,nf))
    do i = 1, nf
      t = mod(i*7, 9) * 20 * DEG
      nrm(:,i) = [sin(t), 0.0_r8, cos(t)]
    end do
    call check(all(perm > 0), 'large perm sanity')
    call check_dual('large', xface(:nf+1), fnode(:p-1))
    call check_dual('large culled', xface(:nf+1), fnode(:p-1), nrm, 50*DEG)
    call brute_comps(xface(:nf+1), fnode(:p-1), compid)
    call check_comps('large', xface(:nf+1), fnode(:p-1), compid)
    call brute_comps(xface(:nf+1), fnode(:p-1), compid, nrm, 50*DEG)
    call check_comps('large culled', xface(:nf+1), fnode(:p-1), compid, nrm, 50*DEG)
  end subroutine

  subroutine brute_comps(xface, fnode, compid, normals, max_angle)
    integer, intent(in) :: xface(:), fnode(:)
    integer, allocatable, intent(out) :: compid(:)
    real(r8), intent(in), optional :: normals(:,:), max_angle
    integer, allocatable :: cls(:), badkey(:,:)
    integer :: nface, j, k, m
    logical :: changed
    nface = size(xface)-1
    call brute(xface, fnode, cls, badkey, normals, max_angle)
    allocate(compid(nface))
    compid = [(j, j=1,nface)]
    changed = .true.
    do while (changed)
      changed = .false.
      do j = 1, nface
        do k = xface(j), xface(j+1)-1
          if (cls(k) > 0) then
            m = min(compid(j), compid(cls(k)))
            if (compid(j) /= m .or. compid(cls(k)) /= m) then
              compid(j) = m; compid(cls(k)) = m; changed = .true.
            end if
          end if
        end do
      end do
    end do
  end subroutine

end program
EOF

(cd "$OBJ" && "$FC" "${FFLAGS[@]}" -c "$SCRATCH/test_dual_graph.F90" -o "$OBJ/test_dual_graph.o") \
  || fail "test driver failed to compile against the solution's interfaces"

LINKOK=0
for attempt in 1 2; do
  if "$FC" -o "$SCRATCH/test_dual_graph" "$OBJ"/*.o >"$SCRATCH/link.err" 2>&1; then LINKOK=1; break; fi
done
((LINKOK)) || { cat "$SCRATCH/link.err" | head -40; fail "link failed"; }

OUT="$SCRATCH/test.out"
timeout 120 "$SCRATCH/test_dual_graph" >"$OUT" 2>&1
rc=$?
cat "$OUT"
((rc == 0)) || fail "test driver exited with status $rc"
grep -qx 'ALL-TESTS-OK' "$OUT" || fail "test driver did not report success"

echo PASS
exit 0
