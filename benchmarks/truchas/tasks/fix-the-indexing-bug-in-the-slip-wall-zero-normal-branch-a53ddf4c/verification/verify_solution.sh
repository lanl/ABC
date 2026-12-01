#!/bin/bash
# Hidden verifier: compiles the solver's src/truchas/flow/flow_operators.F90
# standalone (against minimal stand-ins for the mesh / partitioning / logging
# modules) and checks gradient_cf_vector on a rotated, non-uniform hex mesh.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/src/truchas/flow/flow_operators.F90" ]]; then
  ROOT="$SRC"
elif [[ -f "$SRC/truchas/src/truchas/flow/flow_operators.F90" ]]; then
  ROOT="$SRC/truchas"
else
  echo "flow_operators.F90 not found under $SRC"; echo FAIL; exit 1
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
cd "$SCRATCH"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
FFLAGS="-cpp -O0 -ffree-line-length-none -fimplicit-none -fcheck=bounds -I$ROOT/src/truchas/utilities -J$SCRATCH"

T=$ROOT/src/truchas
for f in utilities/kinds.F90 flow/flow_domain_types.F90 mesh_functions/bndry_func_class.F90 mesh_functions/bndry_vfunc_class.F90; do
  [[ -f $T/$f ]] || { echo "missing $f"; echo FAIL; exit 1; }
done

cat > stubs.F90 <<'FEOF'
module truchas_logging_services
  implicit none
  private
  public :: TLS_fatal, TLS_info, TLS_warn, TLS_error, TLS_panic
contains
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    print *, 'TLS_fatal: ', message
    error stop 3
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    print *, 'TLS_panic: ', message
    error stop 3
  end subroutine
  subroutine TLS_info(message)
    character(*), intent(in) :: message
  end subroutine
  subroutine TLS_warn(message)
    character(*), intent(in) :: message
  end subroutine
  subroutine TLS_error(message)
    character(*), intent(in) :: message
  end subroutine
end module truchas_logging_services

module index_partitioning
  use kinds, only: r8
  implicit none
  private
  type, public :: ip_desc
    integer :: dummy = 0
  end type
  public :: gather_boundary
  interface gather_boundary
    module procedure gb_d1, gb_d2, gb_d3, gb_i1, gb_i2
  end interface
contains
  subroutine gb_d1(ip, x)
    type(ip_desc), intent(in) :: ip
    real(r8), intent(inout) :: x(:)
  end subroutine
  subroutine gb_d2(ip, x)
    type(ip_desc), intent(in) :: ip
    real(r8), intent(inout) :: x(:,:)
  end subroutine
  subroutine gb_d3(ip, x)
    type(ip_desc), intent(in) :: ip
    real(r8), intent(inout) :: x(:,:,:)
  end subroutine
  subroutine gb_i1(ip, x)
    type(ip_desc), intent(in) :: ip
    integer, intent(inout) :: x(:)
  end subroutine
  subroutine gb_i2(ip, x)
    type(ip_desc), intent(in) :: ip
    integer, intent(inout) :: x(:,:)
  end subroutine
end module index_partitioning

module unstr_mesh_type
  use kinds, only: r8
  use index_partitioning
  implicit none
  private
  type, public :: unstr_mesh
    integer :: nnode=0, nface=0, ncell=0
    integer :: nnode_onP=0, nface_onP=0, ncell_onP=0
    integer, allocatable :: xnode(:), xcell(:)
    integer, allocatable :: cell_set_id(:), cell_set_mask(:), face_set_id(:)
    integer, allocatable :: node_set_id(:), node_set_mask(:)
    real(r8), allocatable :: x(:,:), area(:), volume(:)
    type(ip_desc) :: node_ip, face_ip, cell_ip
    integer, allocatable :: xcnode(:), cnode(:)
    integer, allocatable :: xcface(:), cface(:)
    integer, allocatable :: xfnode(:), fnode(:)
    integer, allocatable :: xcnhbr(:), cnhbr(:)
    integer, allocatable :: cfpar(:)
    integer, allocatable :: fcell(:,:)
    real(r8), allocatable :: normal(:,:)
    real(r8), allocatable :: cell_centroid(:,:)
    real(r8), allocatable :: face_centroid(:,:)
    real(r8), allocatable :: face_normal_dist(:)
  end type
end module unstr_mesh_type

subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  print *, 'assertion failed ', file, line
  error stop 3
end subroutine
FEOF

cat > test.F90 <<'FEOF'
module test_bc_types
  use kinds, only: r8
  use bndry_func_class
  use bndry_vfunc_class
  implicit none
  type, extends(bndry_func) :: my_bf
  contains
    procedure :: compute => bf_compute
  end type
  type, extends(bndry_vfunc) :: my_bvf
  contains
    procedure :: compute => bvf_compute
  end type
contains
  subroutine bf_compute(this, t)
    class(my_bf), intent(inout) :: this
    real(r8), intent(in) :: t
  end subroutine
  subroutine bvf_compute(this, t)
    class(my_bvf), intent(inout) :: this
    real(r8), intent(in) :: t
  end subroutine
end module test_bc_types

program test_grad
  use kinds, only: r8
  use unstr_mesh_type
  use flow_operators
  use test_bc_types
  implicit none

  integer, parameter :: nx=4, ny=3, nz=5
  type(unstr_mesh), target :: mesh
  real(r8) :: xc(0:nx), yc(0:ny), zc(0:nz), R(3,3), a, b, c
  real(r8), allocatable :: vel(:,:), g(:,:,:), gref(:,:,:), ds(:,:)
  integer, allocatable :: slip(:), dir(:), btype(:)
  integer :: i, j, k, f, n, d, nf, ns, nd, nfail, ib
  real(r8) :: p(3), nhat(3), vn, vt(3), err, scale, tol, cnt(3)
  integer :: ncase

  ! non-uniform grid lines
  do i = 0, nx; xc(i) = 0.3_r8*i + 0.05_r8*i*i; end do
  do j = 0, ny; yc(j) = 0.5_r8*j + 0.11_r8*j*j; end do
  do k = 0, nz; zc(k) = 0.2_r8*k + 0.03_r8*k*k; end do

  ! rotation matrix (general orientation so normals have all three components)
  a = 0.37_r8; b = -0.81_r8; c = 1.23_r8
  R = matmul(rotz(c), matmul(roty(b), rotx(a)))

  mesh%ncell = nx*ny*nz
  mesh%ncell_onP = mesh%ncell
  nf = (nx+1)*ny*nz + nx*(ny+1)*nz + nx*ny*(nz+1)
  mesh%nface = nf
  mesh%nface_onP = nf
  allocate(mesh%fcell(2,nf), mesh%normal(3,nf), mesh%area(nf), mesh%face_centroid(3,nf))
  allocate(mesh%cell_centroid(3,mesh%ncell), mesh%volume(mesh%ncell))
  allocate(btype(nf))
  btype = 0

  do k = 1, nz; do j = 1, ny; do i = 1, nx
    n = cid(i,j,k)
    p = [0.5_r8*(xc(i-1)+xc(i)), 0.5_r8*(yc(j-1)+yc(j)), 0.5_r8*(zc(k-1)+zc(k))]
    mesh%cell_centroid(:,n) = matmul(R,p)
    mesh%volume(n) = (xc(i)-xc(i-1))*(yc(j)-yc(j-1))*(zc(k)-zc(k-1))
  end do; end do; end do

  ! Faces are numbered in an interleaved/shuffled order so that face and cell
  ! indices are unrelated.  Normal points from fcell(1) out toward fcell(2);
  ! boundary faces have fcell(2)=0 and outward normals.
  f = 0
  do k = 1, nz; do j = 1, ny; do i = 0, nx
    f = f + 1
    call set_face(f, 1, i, j, k)
  end do; end do; end do
  do k = 1, nz; do j = 0, ny; do i = 1, nx
    f = f + 1
    call set_face(f, 2, i, j, k)
  end do; end do; end do
  do k = 0, nz; do j = 1, ny; do i = 1, nx
    f = f + 1
    call set_face(f, 3, i, j, k)
  end do; end do; end do
  if (f /= nf) error stop 2
  call shuffle_faces()

  ! smooth but non-trivial cell-centred vector field
  allocate(vel(3,mesh%ncell))
  do n = 1, mesh%ncell
    p = mesh%cell_centroid(:,n)
    vel(1,n) = 1.3_r8 + sin(1.7_r8*p(1)) + 0.4_r8*p(2)*p(3)
    vel(2,n) = -0.7_r8 + cos(0.9_r8*p(2)+0.3_r8*p(1)) + 0.25_r8*p(3)**2
    vel(3,n) = 0.5_r8*p(1) - 0.8_r8*p(2) + sin(p(3)) + 0.1_r8*n
  end do

  call flow_operators_init(mesh)

  ! independent ds
  allocate(ds(3,nf))
  do f = 1, nf
    if (mesh%fcell(2,f) > 0) then
      ds(:,f) = mesh%cell_centroid(:,mesh%fcell(2,f)) - mesh%cell_centroid(:,mesh%fcell(1,f))
    else
      ds(:,f) = mesh%face_centroid(:,f) - mesh%cell_centroid(:,mesh%fcell(1,f))
    end if
    ds(:,f) = ds(:,f)/sum(ds(:,f)**2)
  end do

  allocate(g(3,3,nf), gref(3,3,nf))
  nfail = 0
  scale = maxval(abs(vel))*maxval(abs(ds))
  tol = 1.0e-11_r8*scale

  do ncase = 1, 3
    ! boundary face classification for this case
    ns = 0; nd = 0
    btype = 0
    do f = 1, nf
      if (mesh%fcell(2,f) == 0) then
        ib = mod(f*7 + ncase*3, 5)
        select case (ncase)
        case (1)
          btype(f) = 1                       ! all boundary faces slip
        case (2)
          if (ib < 3) then; btype(f) = 1; else; btype(f) = 2; end if
        case (3)
          if (ib == 0) then; btype(f) = 0; else if (ib < 4) then; btype(f) = 1; else; btype(f) = 2; end if
        end select
      end if
    end do
    ns = count(btype == 1); nd = count(btype == 2)
    if (allocated(slip)) deallocate(slip)
    if (allocated(dir)) deallocate(dir)
    allocate(slip(ns), dir(nd))
    slip = pack([(f, f=1,nf)], btype == 1)
    dir = pack([(f, f=1,nf)], btype == 2)
    ! reverse slip list order to make list order independent of face order
    slip = slip(ns:1:-1)

    block
      type(my_bf) :: zbc
      type(my_bvf) :: dbc
      allocate(zbc%index(ns), zbc%value(ns))
      zbc%index = slip
      zbc%value = 0.0_r8
      allocate(dbc%index(nd), dbc%value(3,nd))
      dbc%index = dir
      do i = 1, nd
        dbc%value(:,i) = [0.2_r8*i, -0.1_r8*i, 0.05_r8*i*i]
      end do

      ! reference
      gref = 0.0_r8
      do f = 1, nf
        if (mesh%fcell(2,f) > 0) then
          do d = 1, 3
            gref(:,d,f) = ds(:,f)*(vel(d,mesh%fcell(2,f)) - vel(d,mesh%fcell(1,f)))
          end do
        end if
      end do
      do i = 1, ns
        f = slip(i); n = mesh%fcell(1,f)
        nhat = mesh%normal(:,f)/norm2(mesh%normal(:,f))
        vn = dot_product(vel(:,n), nhat)
        vt = vel(:,n) - vn*nhat
        do d = 1, 3
          gref(:,d,f) = ds(:,f)*(vt(d) - vel(d,n))
        end do
      end do
      if (ncase >= 2) then
        do i = 1, nd
          f = dir(i); n = mesh%fcell(1,f)
          do d = 1, 3
            gref(:,d,f) = ds(:,f)*(dbc%value(d,i) - vel(d,n))
          end do
        end do
        g = huge(1.0_r8)
        call gradient_cf(g, vel, zbc, dbc)
      else
        g = huge(1.0_r8)
        call gradient_cf(g, vel, zero_normal_bc=zbc)
      end if

      cnt = 0
      do f = 1, nf
        err = maxval(abs(g(:,:,f) - gref(:,:,f)))
        if (.not. (err <= tol)) then
          if (btype(f) == 1 .and. mesh%fcell(2,f) == 0) then
            cnt(1) = cnt(1) + 1
          else if (mesh%fcell(2,f) > 0) then
            cnt(2) = cnt(2) + 1
          else
            cnt(3) = cnt(3) + 1
          end if
        end if
      end do
      print '(a,i0,a,3(1x,i0),a,3(1x,i0))', 'case ', ncase, ': mismatched faces (slip interior other) =', &
          nint(cnt), '  ns nd nf =', ns, nd, nf
      if (sum(cnt) > 0) nfail = nfail + 1
    end block
  end do

  if (nfail > 0) then
    print *, 'RESULT: mismatch'
    error stop 1
  end if
  print *, 'RESULT: ok'

contains

  integer function cid(i,j,k)
    integer, intent(in) :: i,j,k
    cid = i + nx*((j-1) + ny*(k-1))
  end function

  function rotx(t) result(m)
    real(r8), intent(in) :: t
    real(r8) :: m(3,3)
    m = reshape([1.0_r8,0.0_r8,0.0_r8, 0.0_r8,cos(t),sin(t), 0.0_r8,-sin(t),cos(t)],[3,3])
  end function
  function roty(t) result(m)
    real(r8), intent(in) :: t
    real(r8) :: m(3,3)
    m = reshape([cos(t),0.0_r8,-sin(t), 0.0_r8,1.0_r8,0.0_r8, sin(t),0.0_r8,cos(t)],[3,3])
  end function
  function rotz(t) result(m)
    real(r8), intent(in) :: t
    real(r8) :: m(3,3)
    m = reshape([cos(t),sin(t),0.0_r8, -sin(t),cos(t),0.0_r8, 0.0_r8,0.0_r8,1.0_r8],[3,3])
  end function

  subroutine set_face(f, dir, i, j, k)
    integer, intent(in) :: f, dir, i, j, k
    integer :: c1, c2, nmax, idx
    real(r8) :: p(3), e(3), ar, sgn
    e = 0.0_r8; e(dir) = 1.0_r8
    select case (dir)
    case (1)
      idx = i; nmax = nx
      p = [xc(i), 0.5_r8*(yc(j-1)+yc(j)), 0.5_r8*(zc(k-1)+zc(k))]
      ar = (yc(j)-yc(j-1))*(zc(k)-zc(k-1))
      c1 = 0; c2 = 0
      if (i > 0) c1 = cid(i,j,k)
      if (i < nx) c2 = cid(i+1,j,k)
    case (2)
      idx = j; nmax = ny
      p = [0.5_r8*(xc(i-1)+xc(i)), yc(j), 0.5_r8*(zc(k-1)+zc(k))]
      ar = (xc(i)-xc(i-1))*(zc(k)-zc(k-1))
      c1 = 0; c2 = 0
      if (j > 0) c1 = cid(i,j,k)
      if (j < ny) c2 = cid(i,j+1,k)
    case default
      idx = k; nmax = nz
      p = [0.5_r8*(xc(i-1)+xc(i)), 0.5_r8*(yc(j-1)+yc(j)), zc(k)]
      ar = (xc(i)-xc(i-1))*(yc(j)-yc(j-1))
      c1 = 0; c2 = 0
      if (k > 0) c1 = cid(i,j,k)
      if (k < nz) c2 = cid(i,j,k+1)
    end select
    ! normal points from fcell(1) toward fcell(2) (outward on the boundary)
    if (c1 == 0) then
      mesh%fcell(1,f) = c2; mesh%fcell(2,f) = 0; sgn = -1.0_r8
    else
      mesh%fcell(1,f) = c1; mesh%fcell(2,f) = c2; sgn = 1.0_r8
    end if
    mesh%face_centroid(:,f) = matmul(R,p)
    mesh%normal(:,f) = sgn*ar*matmul(R,e)
    mesh%area(f) = ar
  end subroutine

  subroutine shuffle_faces()
    integer :: perm(nf), m, t, s
    integer, allocatable :: fc(:,:)
    real(r8), allocatable :: nn(:,:), aa(:), cc(:,:)
    perm = [(m, m=1,nf)]
    s = 12345
    do m = nf, 2, -1
      s = mod(1103515245*s + 12345, 2147483647)
      if (s < 0) s = -s
      t = 1 + mod(s, m)
      i = perm(m); perm(m) = perm(t); perm(t) = i
    end do
    fc = mesh%fcell(:,perm); nn = mesh%normal(:,perm); aa = mesh%area(perm); cc = mesh%face_centroid(:,perm)
    mesh%fcell = fc; mesh%normal = nn; mesh%area = aa; mesh%face_centroid = cc
  end subroutine

end program test_grad
FEOF

build() {
  $FC $FFLAGS -c $T/utilities/kinds.F90 &&
  $FC $FFLAGS -c $T/flow/flow_domain_types.F90 &&
  $FC $FFLAGS -c $T/mesh_functions/bndry_func_class.F90 &&
  $FC $FFLAGS -c $T/mesh_functions/bndry_vfunc_class.F90 &&
  $FC $FFLAGS -c stubs.F90 &&
  $FC $FFLAGS -c $T/flow/flow_operators.F90 &&
  $FC $FFLAGS -c test.F90 &&
  $FC -o test_grad test.o flow_operators.o stubs.o bndry_vfunc_class.o bndry_func_class.o flow_domain_types.o kinds.o
}

if ! build > build.log 2>&1; then
  cat build.log
  echo "compilation of flow_operators.F90 test harness failed"
  echo FAIL
  exit 1
fi

if ./test_grad > run.log 2>&1; then
  cat run.log
  if grep -q 'RESULT: ok' run.log; then
    echo PASS
    exit 0
  fi
fi
cat run.log
echo FAIL
exit 1
