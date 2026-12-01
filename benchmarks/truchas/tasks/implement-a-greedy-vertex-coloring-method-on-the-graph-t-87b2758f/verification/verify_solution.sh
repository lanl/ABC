#!/bin/bash
# Hidden verifier: greedy vertex coloring on TYPE(GRAPH) and RE_PATCH%PATCH_COLORING.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

die() { echo "ERROR: $*"; echo FAIL; exit 1; }

# Locate the source root (tree may be the repo root or contain truchas/)
ROOT=""
for c in "$SRC" "$SRC/truchas"; do
  if [[ -f "$c/src/truchas/utilities/graph_type.F90" ]]; then ROOT="$c"; break; fi
done
[[ -n "$ROOT" ]] || die "cannot locate src/truchas/utilities/graph_type.F90 under $SRC"

S="$ROOT/src"
U="$S/truchas/utilities"
R="$S/tools/RadE"
P="$R/patching"
E="$S/truchas/physics/enclosure_radiation"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
export OMPI_FC=$FC
export OMPI_CC=gcc-11
command -v gcc-11 >/dev/null 2>&1 || export OMPI_CC=gcc
MPIFC=mpif90
command -v $MPIFC >/dev/null 2>&1 || die "mpif90 not found"

cd "$SCRATCH"
mkdir -p obj
cd obj

cat > f90_assert_stub.F90 <<'EOF'
subroutine f90_assert (file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') "Assertion failed at ", file, ":", line
  error stop 3
end subroutine
EOF

FFLAGS=(-cpp -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DUSE_MPI
        -ffree-line-length-none -fimplicit-none -fallow-invalid-boz
        -I"$U" -I"$R" -I"$P" -I/opt/truchas-tpl/include -I.)

$MPIFC "${FFLAGS[@]}" -c f90_assert_stub.F90 -o f90_assert_stub.o || die "stub compile"

# Candidate source files (directory globs so that solver-added modules in
# these directories are picked up too).
CANDS=()
for f in "$U"/*.F90 "$U"/*.f90 "$P"/*.F90 "$P"/*.f90 \
         "$R"/scl.F90 "$R"/re_utilities.F90 "$R"/re_encl_type.F90 \
         "$S"/truchas/distributed_mesh/cell_topology.F90 \
         "$E"/netcdf_c_binding.F90 "$E"/netcdf_file_type.F90 "$E"/rad_encl_file_type.F90; do
  [[ -f "$f" ]] || continue
  case "$(basename "$f")" in
    f90_assert.F90) continue ;;
  esac
  CANDS+=("$f")
done

# Fixed-point compile loop (dependency order agnostic).
declare -A DONE
for pass in $(seq 1 30); do
  progress=0
  for f in "${CANDS[@]}"; do
    [[ -n "${DONE[$f]:-}" ]] && continue
    o="$(echo "$f" | md5sum | cut -c1-12)_$(basename "${f%.*}").o"
    if $MPIFC "${FFLAGS[@]}" -c "$f" -o "$o" >/dev/null 2>&1; then
      DONE[$f]="$o"; progress=1
    fi
  done
  [[ $progress -eq 1 ]] || break
done

[[ -n "${DONE[$U/graph_type.F90]:-}" ]] || {
  $MPIFC "${FFLAGS[@]}" -c "$U/graph_type.F90" -o /dev/null 2>&1 | tail -20
  die "graph_type.F90 does not compile"; }
[[ -n "${DONE[$P/re_patch_type.F90]:-}" ]] || {
  $MPIFC "${FFLAGS[@]}" -c "$P/re_patch_type.F90" -o /dev/null 2>&1 | tail -20
  die "re_patch_type.F90 does not compile"; }

OBJS=(f90_assert_stub.o)
for f in "${!DONE[@]}"; do OBJS+=("${DONE[$f]}"); done
mpicc -c "$R/scl_f77.c" -o scl_f77.o >/dev/null 2>&1 && OBJS+=(scl_f77.o)

LIBS=(-L/opt/truchas-tpl/lib -lnetcdf -Wl,-rpath,/opt/truchas-tpl/lib)

link() { # main.o exe
  # Try linking with all objects; on failure fall back to a minimal set.
  $MPIFC "$1" "${OBJS[@]}" "${LIBS[@]}" -o "$2" 2>"$2.log" && return 0
  cat "$2.log" | tail -20
  return 1
}

cat > test_coloring.F90 <<'EOF'
program test_coloring
  use graph_type
  implicit none
  integer :: nfail = 0
  integer :: seed = 12345

  call t_single
  call t_edgeless
  call t_clique(2)
  call t_clique(5)
  call t_clique(9)
  call t_path(7)
  call t_cycle(6)
  call t_cycle(7)
  call t_star(8)
  call t_components
  call t_clique_dups
  call t_bipartite
  call t_random(50, 0.1)
  call t_random(200, 0.03)
  call t_random(120, 0.5)
  call t_self_edge

  if (nfail == 0) then
    print '(a)', 'GRAPH_COLORING_OK'
  else
    print '(a,i0)', 'GRAPH_COLORING_FAILURES=', nfail
    error stop 1
  end if

contains

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    print '(2a)', 'FAIL: ', msg
  end subroutine

  !! Check coloring against an independent edge list (undirected)
  subroutine check(name, g, n, ei, ej, exact)
    character(*), intent(in) :: name
    type(graph), intent(in) :: g
    integer, intent(in) :: n, ei(:), ej(:)
    integer, intent(in), optional :: exact
    integer, allocatable :: vcolor(:)
    integer :: ncolor, k, dmax, c
    integer :: deg(n)
    logical :: adj(n,n)
    adj = .false.
    do k = 1, size(ei)
      if (ei(k) /= ej(k)) then
        adj(ei(k),ej(k)) = .true.; adj(ej(k),ei(k)) = .true.
      end if
    end do
    do k = 1, n
      deg(k) = count(adj(:,k))
    end do
    dmax = 0
    if (n > 0) dmax = maxval(deg)
    ncolor = -999
    call g%vertex_coloring(vcolor, ncolor)
    if (.not.allocated(vcolor)) then
      call fail(name//': vcolor not allocated'); return
    end if
    if (size(vcolor) /= n) then
      call fail(name//': wrong vcolor size'); return
    end if
    if (any(vcolor < 1) .or. any(vcolor > ncolor)) then
      call fail(name//': color out of range [1,ncolor]'); return
    end if
    if (ncolor /= maxval(vcolor)) call fail(name//': ncolor /= max color')
    do c = 1, ncolor
      if (count(vcolor == c) == 0) then
        call fail(name//': some color in [1,ncolor] unused'); exit
      end if
    end do
    if (ncolor > dmax + 1) call fail(name//': ncolor > maxdegree+1')
    do k = 1, size(ei)
      if (ei(k) /= ej(k)) then
        if (vcolor(ei(k)) == vcolor(ej(k))) then
          call fail(name//': adjacent vertices share a color'); exit
        end if
      end if
    end do
    if (present(exact)) then
      if (ncolor /= exact) call fail(name//': wrong number of colors')
    end if
  end subroutine

  subroutine t_single
    type(graph) :: g
    integer :: e(0)
    call g%init(1)
    call check('single', g, 1, e, e, exact=1)
  end subroutine

  subroutine t_edgeless
    type(graph) :: g
    integer :: e(0)
    call g%init(6)
    call check('edgeless', g, 6, e, e, exact=1)
  end subroutine

  subroutine t_clique(m)
    integer, intent(in) :: m
    type(graph) :: g
    integer :: i, j, k
    integer, allocatable :: ei(:), ej(:)
    allocate(ei(m*(m-1)/2), ej(m*(m-1)/2))
    call g%init(m)
    k = 0
    do i = 1, m
      do j = i+1, m
        k = k + 1; ei(k) = i; ej(k) = j
        call g%add_edge(j, i)
      end do
    end do
    call check('clique', g, m, ei, ej, exact=m)
  end subroutine

  subroutine t_path(m)
    integer, intent(in) :: m
    type(graph) :: g
    integer :: i
    integer :: ei(m-1), ej(m-1)
    call g%init(m)
    do i = 1, m-1
      ei(i) = i; ej(i) = i+1
      call g%add_edge(i, i+1)
    end do
    call check('path', g, m, ei, ej)
  end subroutine

  subroutine t_cycle(m)
    integer, intent(in) :: m
    type(graph) :: g
    integer :: i
    integer :: ei(m), ej(m)
    call g%init(m)
    do i = 1, m
      ei(i) = i; ej(i) = modulo(i, m) + 1
      call g%add_edge(ej(i), ei(i))
    end do
    call check('cycle', g, m, ei, ej)
  end subroutine

  subroutine t_star(m)
    integer, intent(in) :: m
    type(graph) :: g
    integer :: i
    integer :: ei(m), ej(m)
    call g%init(m+1)
    do i = 1, m
      ei(i) = m+1; ej(i) = i
    end do
    call g%add_edge(m+1, ej)
    call check('star', g, m+1, ei, ej)
  end subroutine

  subroutine t_components
    type(graph) :: g
    integer :: ei(10), ej(10)
    call g%init(12)
    ei = [1,2,3, 5,6,7,8, 10, 11, 4]
    ej = [2,3,1, 6,7,8,5, 11, 12, 4]
    call g%add_edge(1,2); call g%add_edge(2,3); call g%add_edge(3,1)
    call g%add_edge(5,6); call g%add_edge(6,7); call g%add_edge(7,8); call g%add_edge(8,5)
    call g%add_edge(10,11); call g%add_edge(11,12)
    call g%add_edge(4,4)  ! ignored self edge
    call check('components', g, 12, ei, ej)
  end subroutine

  subroutine t_clique_dups
    type(graph) :: g
    integer :: ei(9), ej(9)
    call g%init(7)
    call g%add_clique([2,4,6,7])
    call g%add_clique([1,2,3])
    call g%add_edge(4,2); call g%add_edge(2,4)
    ei = [2,2,2,4,4,6, 1,1,2]
    ej = [4,6,7,6,7,7, 2,3,3]
    call check('clique_dups', g, 7, ei, ej)
  end subroutine

  !! Complete bipartite K(4,5) plus pendant
  subroutine t_bipartite
    type(graph) :: g
    integer :: i, j, k
    integer :: ei(21), ej(21)
    call g%init(10)
    k = 0
    do i = 1, 4
      do j = 5, 9
        k = k + 1; ei(k) = i; ej(k) = j
        call g%add_edge(i, j)
      end do
    end do
    k = k + 1; ei(k) = 10; ej(k) = 9
    call g%add_edge(10, 9)
    call check('bipartite', g, 10, ei(:k), ej(:k))
  end subroutine

  integer function rnd(m)
    integer, intent(in) :: m
    seed = modulo(seed * 1103515245 + 12345, 2147483647)
    if (seed < 0) seed = -seed
    rnd = modulo(seed, m)
  end function

  subroutine t_random(m, p)
    integer, intent(in) :: m
    real, intent(in) :: p
    type(graph) :: g
    integer :: i, j, k
    integer, allocatable :: ei(:), ej(:)
    allocate(ei(m*m), ej(m*m))
    call g%init(m)
    k = 0
    do i = 1, m
      do j = i+1, m
        if (rnd(100000) < int(p*100000)) then
          k = k + 1; ei(k) = i; ej(k) = j
          if (rnd(2) == 0) then
            call g%add_edge(i, j)
          else
            call g%add_edge(j, i)
          end if
        end if
      end do
    end do
    call check('random', g, m, ei(:k), ej(:k))
  end subroutine

  subroutine t_self_edge
    type(graph) :: g
    integer, allocatable :: vcolor(:)
    integer :: ncolor
    call g%init(4, self_edge=.true.)
    call g%add_edge(1,2); call g%add_edge(2,3); call g%add_edge(3,3)
    allocate(vcolor(4))
    vcolor = 1
    call g%vertex_coloring(vcolor, ncolor)
    if (allocated(vcolor)) call fail('self_edge: vcolor should be unallocated')
  end subroutine

end program
EOF

cat > test_pcolor.F90 <<'EOF'
program test_pcolor
  use re_encl_type
  use re_patch_type
  implicit none
  integer :: nfail = 0

  call t_grid(6, 5, 1)   ! one face per patch on a grid
  call t_grid(8, 8, 2)   ! 2x2 blocks
  call t_grid(9, 7, 3)   ! 3x3 blocks (ragged)
  call t_stripes
  call t_cube
  call t_disconnected

  if (nfail == 0) then
    print '(a)', 'PATCH_COLORING_OK'
  else
    print '(a,i0)', 'PATCH_COLORING_FAILURES=', nfail
    error stop 1
  end if

contains

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    print '(2a)', 'FAIL: ', msg
  end subroutine

  !! Build an nx-by-ny planar quad surface
  subroutine make_grid(e, nx, ny)
    type(encl), intent(out) :: e
    integer, intent(in) :: nx, ny
    integer :: i, j, f, n
    e%name = 'grid'
    e%nnode = (nx+1)*(ny+1)
    e%nface = nx*ny
    allocate(e%x(3,e%nnode), e%xface(e%nface+1), e%fnode(4*e%nface))
    do j = 0, ny
      do i = 0, nx
        n = 1 + i + j*(nx+1)
        e%x(:,n) = [real(i,kind(e%x)), real(j,kind(e%x)), 0.0_8]
      end do
    end do
    f = 0
    do j = 0, ny-1
      do i = 0, nx-1
        f = f + 1
        n = 1 + i + j*(nx+1)
        e%xface(f) = 4*(f-1) + 1
        e%fnode(4*(f-1)+1:4*f) = [n, n+1, n+nx+2, n+nx+1]
      end do
    end do
    e%xface(e%nface+1) = 4*e%nface + 1
  end subroutine

  !! Check pcolor against brute-force patch adjacency (shared edges)
  subroutine check(name, e, p)
    character(*), intent(in) :: name
    type(encl), intent(in) :: e
    type(re_patch), intent(in) :: p
    integer, allocatable :: pcolor(:)
    logical, allocatable :: adj(:,:)
    integer :: f1, f2, a, b, k1, k2, n1, n2, dmax, i
    allocate(adj(p%npatch,p%npatch))
    adj = .false.
    do f1 = 1, e%nface
      n1 = e%xface(f1+1) - e%xface(f1)
      do f2 = 1, e%nface
        if (f1 == f2) cycle
        n2 = e%xface(f2+1) - e%xface(f2)
        do k1 = 0, n1-1
          a = e%fnode(e%xface(f1)+k1)
          b = e%fnode(e%xface(f1)+modulo(k1+1,n1))
          do k2 = 0, n2-1
            if (e%fnode(e%xface(f2)+k2) == b .and. &
                e%fnode(e%xface(f2)+modulo(k2+1,n2)) == a) then
              if (p%f2p_map(f1) /= p%f2p_map(f2)) then
                adj(p%f2p_map(f1),p%f2p_map(f2)) = .true.
                adj(p%f2p_map(f2),p%f2p_map(f1)) = .true.
              end if
            end if
          end do
        end do
      end do
    end do
    dmax = 0
    do i = 1, p%npatch
      dmax = max(dmax, count(adj(:,i)))
    end do
    pcolor = p%patch_coloring(e)
    if (.not.allocated(pcolor)) then
      call fail(name//': pcolor not allocated'); return
    end if
    if (size(pcolor) /= p%npatch) then
      call fail(name//': wrong pcolor size'); return
    end if
    if (any(pcolor < 1) .or. any(pcolor > dmax+1)) then
      call fail(name//': color out of range [1, maxdegree+1]'); return
    end if
    do a = 1, p%npatch
      do b = a+1, p%npatch
        if (adj(a,b) .and. pcolor(a) == pcolor(b)) then
          call fail(name//': adjacent patches share a color'); return
        end if
      end do
    end do
    if (dmax > 0 .and. maxval(pcolor) < 2) call fail(name//': too few colors')
  end subroutine

  subroutine t_grid(nx, ny, bs)
    integer, intent(in) :: nx, ny, bs
    type(encl) :: e
    type(re_patch) :: p
    integer :: i, j, f, npx
    call make_grid(e, nx, ny)
    npx = (nx + bs - 1)/bs
    p%has_patches = .true.
    p%npatch = npx * ((ny + bs - 1)/bs)
    allocate(p%f2p_map(e%nface))
    f = 0
    do j = 0, ny-1
      do i = 0, nx-1
        f = f + 1
        p%f2p_map(f) = 1 + i/bs + (j/bs)*npx
      end do
    end do
    call check('grid', e, p)
  end subroutine

  !! Patches as interleaved columns with a permuted numbering
  subroutine t_stripes
    type(encl) :: e
    type(re_patch) :: p
    integer :: i, j, f
    integer, parameter :: perm(10) = [7,3,10,1,5,9,2,8,4,6]
    call make_grid(e, 10, 4)
    p%has_patches = .true.
    p%npatch = 10
    allocate(p%f2p_map(e%nface))
    f = 0
    do j = 0, 3
      do i = 0, 9
        f = f + 1
        p%f2p_map(f) = perm(i+1)
      end do
    end do
    call check('stripes', e, p)
  end subroutine

  !! Closed cube surface subdivided 2x2 per side; patch = cube side
  subroutine t_cube
    type(encl) :: e
    type(re_patch) :: p
    integer :: nid(0:2,0:2,0:2)
    integer :: i, j, k, n, f, s
    real(8) :: xx(3,27)
    n = 0
    do k = 0, 2
      do j = 0, 2
        do i = 0, 2
          n = n + 1
          nid(i,j,k) = n
          xx(:,n) = [real(i,8), real(j,8), real(k,8)]
        end do
      end do
    end do
    e%name = 'cube'
    e%nnode = 27
    e%nface = 24
    allocate(e%x(3,27), e%xface(25), e%fnode(96), p%f2p_map(24))
    e%x = xx
    f = 0
    do s = 1, 6
      do j = 0, 1
        do i = 0, 1
          f = f + 1
          e%xface(f) = 4*(f-1)+1
          select case (s)
          case (1) ! z=0, outward -z
            e%fnode(4*f-3:4*f) = [nid(i,j,0), nid(i,j+1,0), nid(i+1,j+1,0), nid(i+1,j,0)]
          case (2) ! z=2, +z
            e%fnode(4*f-3:4*f) = [nid(i,j,2), nid(i+1,j,2), nid(i+1,j+1,2), nid(i,j+1,2)]
          case (3) ! y=0, -y
            e%fnode(4*f-3:4*f) = [nid(i,0,j), nid(i+1,0,j), nid(i+1,0,j+1), nid(i,0,j+1)]
          case (4) ! y=2, +y
            e%fnode(4*f-3:4*f) = [nid(i,2,j), nid(i,2,j+1), nid(i+1,2,j+1), nid(i+1,2,j)]
          case (5) ! x=0, -x
            e%fnode(4*f-3:4*f) = [nid(0,i,j), nid(0,i,j+1), nid(0,i+1,j+1), nid(0,i+1,j)]
          case (6) ! x=2, +x
            e%fnode(4*f-3:4*f) = [nid(2,i,j), nid(2,i+1,j), nid(2,i+1,j+1), nid(2,i,j+1)]
          end select
          p%f2p_map(f) = s
        end do
      end do
    end do
    e%xface(25) = 97
    p%has_patches = .true.
    p%npatch = 6
    call check('cube', e, p)
  end subroutine

  !! Two separate grids in one enclosure; patches per face row
  subroutine t_disconnected
    type(encl) :: e, e1
    type(re_patch) :: p
    integer :: f
    call make_grid(e1, 3, 3)
    e%name = 'two'
    e%nnode = 2*e1%nnode
    e%nface = 2*e1%nface
    allocate(e%x(3,e%nnode), e%xface(e%nface+1), e%fnode(2*size(e1%fnode)))
    e%x(:,:e1%nnode) = e1%x
    e%x(:,e1%nnode+1:) = e1%x
    e%x(3,e1%nnode+1:) = 5.0_8
    e%fnode(:size(e1%fnode)) = e1%fnode
    e%fnode(size(e1%fnode)+1:) = e1%fnode + e1%nnode
    do f = 1, e%nface+1
      e%xface(f) = 4*(f-1)+1
    end do
    p%has_patches = .true.
    p%npatch = 6
    allocate(p%f2p_map(e%nface))
    do f = 1, e%nface
      p%f2p_map(f) = 1 + (f-1)/3
    end do
    call check('disconnected', e, p)
  end subroutine

end program
EOF

# The link of everything may pull in objects with unresolved externals; use
# a library archive so only needed members are linked.
ar rcs libv.a "${OBJS[@]}" || die "ar failed"
OBJS=()
LIBS=(-L. -lv -L/opt/truchas-tpl/lib -lnetcdf -Wl,-rpath,/opt/truchas-tpl/lib)

$MPIFC "${FFLAGS[@]}" -c test_coloring.F90 -o test_coloring.o 2>&1 | tail -20
[[ -f test_coloring.o ]] || die "graph coloring test does not compile against TYPE(GRAPH) (expected 'call g%vertex_coloring(vcolor, ncolor)')"
link test_coloring.o tcolor || die "graph coloring test link failed"

$MPIFC "${FFLAGS[@]}" -c test_pcolor.F90 -o test_pcolor.o 2>&1 | tail -20
[[ -f test_pcolor.o ]] || die "patch coloring test does not compile against TYPE(RE_PATCH) (expected 'pcolor = p%patch_coloring(e)')"
link test_pcolor.o tpcolor || die "patch coloring test link failed"

ok=1
out1="$(timeout 120 ./tcolor 2>&1)"; rc1=$?
echo "$out1"
if [[ $rc1 -ne 0 ]] || ! grep -qx 'GRAPH_COLORING_OK' <<<"$out1"; then ok=0; echo "graph vertex coloring checks failed (rc=$rc1)"; fi

out2="$(timeout 120 ./tpcolor 2>&1)"; rc2=$?
echo "$out2"
if [[ $rc2 -ne 0 ]] || ! grep -qx 'PATCH_COLORING_OK' <<<"$out2"; then ok=0; echo "patch coloring checks failed (rc=$rc2)"; fi

if [[ $ok -eq 1 ]]; then
  echo PASS
  exit 0
fi
echo FAIL
exit 1
