#!/bin/bash
# Hidden verifier: bndry_only option for bndry_face_{func,vfunc}/group builder,
# flow BC factory accepting interior faces, and flow prediction skipping
# interior velocity-Dirichlet faces.
#
# The stock CMake configure cannot be used at this historical revision in the
# grading image (no config/linux-gcc.cmake, no SWIG/Python headers), so this
# verifier compiles the needed Truchas modules directly with gfortran-11
# against a serial PGSLib built from the tree and the prebuilt TPLs.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/truchas" ]]; then SRC="$SRC/truchas"; fi
T="$SRC/src/truchas"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -d "$T/mesh_functions" && -d "$T/flow" ]] || fail "Truchas source not found under $SRC"
[[ -d "$SRC/src/packages/pgslib" ]] || fail "pgslib sources not found"

FC=gfortran-11; CC=gcc-11
command -v $FC >/dev/null || FC=gfortran
command -v $CC >/dev/null || CC=gcc

mkdir -p "$SCRATCH/tests" "$SCRATCH/pgsw" "$SCRATCH/pgsb" "$SCRATCH/obj"
cat > "$SCRATCH/order.py" <<'PYEOF'
import re,os,sys
root=sys.argv[1]; targets=[t.lower() for t in sys.argv[2:]]
mod2file={}; uses={}
skip=('/Test','/test','/tools/','/packages/')
for d,_,fs in os.walk(root):
    if any(s in d+'/' for s in skip): continue
    for f in sorted(fs):
        if not f.endswith(('.F90','.f90')): continue
        p=os.path.join(d,f); t=open(p,errors='ignore').read()
        t=re.sub(r'!.*','',t)
        for m in re.findall(r'^\s*module\s+(\w+)\s*$',t,re.M|re.I):
            if m.lower()!='procedure': mod2file.setdefault(m.lower(),p)
        uses[p]=set(u.lower() for u in re.findall(r'^\s*use\s*(?:,\s*(?:intrinsic|non_intrinsic)\s*)?(?:::)?\s*(\w+)',t,re.M|re.I))
order=[]; state={}
def visit(p):
    if state.get(p)==2: return
    if state.get(p)==1: return
    state[p]=1
    for u in sorted(uses[p]):
        if u in mod2file and mod2file[u]!=p: visit(mod2file[u])
    state[p]=2; order.append(p)
for t in targets:
    if t not in mod2file: sys.exit('module not found: '+t)
    visit(mod2file[t])
print('\n'.join(order))
PYEOF
cat > "$SCRATCH/tests/mesh_fixture.F90" <<'F90EOF'
module verify_mesh_fixture
  use kinds, only: r8
  use unstr_mesh_type
  use bitfield_type
  implicit none
  private
  public :: build_mesh
contains
  !! 3 cells in a row along x. Face 1: x=0 bndry (set 10); faces 2,3: interior
  !! x=1,x=2 (set 20); face 4: x=3 bndry (set 30); faces 5-16: side bndry (set 40).
  !! Face 3 alone also belongs to set 50 (interior).
  subroutine build_mesh(mesh)
    type(unstr_mesh), intent(out), target :: mesh
    integer :: c, f, k, j
    mesh%ncell = 3; mesh%ncell_onP = 3
    mesh%nface = 16; mesh%nface_onP = 16
    mesh%nnode = 16; mesh%nnode_onP = 16
    allocate(mesh%face_set_id(5))
    mesh%face_set_id = [10, 20, 30, 40, 50]
    allocate(mesh%face_set_mask(16))
    mesh%face_set_mask = ZERO_BITFIELD
    mesh%face_set_mask(1) = ibset(ibset(ZERO_BITFIELD, 0), 1)
    mesh%face_set_mask(2) = ibset(ZERO_BITFIELD, 2)
    mesh%face_set_mask(3) = ibset(ibset(ZERO_BITFIELD, 2), 5)
    mesh%face_set_mask(4) = ibset(ibset(ZERO_BITFIELD, 0), 3)
    do f = 5, 16
      mesh%face_set_mask(f) = ibset(ibset(ZERO_BITFIELD, 0), 4)
    end do
    allocate(mesh%xcface(4), mesh%cface(18), mesh%xcnhbr(4), mesh%cnhbr(18))
    allocate(mesh%fcell(2,16), mesh%volume(3), mesh%area(16))
    allocate(mesh%x(3,16), mesh%xfnode(17), mesh%fnode(16))
    mesh%fcell = 0
    do c = 1, 3
      mesh%xcface(c) = 1 + 6*(c-1)
      mesh%xcnhbr(c) = 1 + 6*(c-1)
      k = mesh%xcface(c)
      mesh%cface(k) = c
      mesh%cface(k+1) = c + 1
      do j = 1, 4
        mesh%cface(k+1+j) = 4 + 4*(c-1) + j
      end do
      mesh%cnhbr(k:k+5) = 0
      if (c > 1) mesh%cnhbr(k) = c - 1
      if (c < 3) mesh%cnhbr(k+1) = c + 1
    end do
    mesh%xcface(4) = 19; mesh%xcnhbr(4) = 19
    mesh%fcell(1,1) = 1
    mesh%fcell(1,2) = 1; mesh%fcell(2,2) = 2
    mesh%fcell(1,3) = 2; mesh%fcell(2,3) = 3
    mesh%fcell(1,4) = 3
    do c = 1, 3
      do j = 1, 4
        mesh%fcell(1, 4+4*(c-1)+j) = c
      end do
    end do
    mesh%volume = 1.0_r8
    mesh%area = 1.0_r8
    do f = 1, 16
      mesh%xfnode(f) = f
      mesh%fnode(f) = f
    end do
    mesh%xfnode(17) = 17
    do f = 1, 4
      mesh%x(:,f) = [real(f-1,r8), 0.5_r8, 0.5_r8]
    end do
    do c = 1, 3
      mesh%x(:,4+4*(c-1)+1) = [c-0.5_r8, 0.0_r8, 0.5_r8]
      mesh%x(:,4+4*(c-1)+2) = [c-0.5_r8, 1.0_r8, 0.5_r8]
      mesh%x(:,4+4*(c-1)+3) = [c-0.5_r8, 0.5_r8, 0.0_r8]
      mesh%x(:,4+4*(c-1)+4) = [c-0.5_r8, 0.5_r8, 1.0_r8]
    end do
  end subroutine build_mesh
end module verify_mesh_fixture
F90EOF
cat > "$SCRATCH/tests/check_util.F90" <<'F90EOF'
module verify_check_util
  implicit none
  integer, save :: nfail = 0
contains
  subroutine check(cond, msg)
    logical, intent(in) :: cond
    character(*), intent(in) :: msg
    if (cond) then
      write(*,'(a)') 'ok:   ' // msg
    else
      write(*,'(a)') 'FAILED: ' // msg
      nfail = nfail + 1
    end if
  end subroutine
  subroutine finish()
    if (nfail > 0) then
      write(*,'(a,i0,a)') 'TEST RESULT: ', nfail, ' failure(s)'
      stop 1
    end if
    write(*,'(a)') 'TEST RESULT: all passed'
  end subroutine
  logical function same_set(a, b)
    integer, intent(in) :: a(:), b(:)
    integer :: i
    same_set = size(a) == size(b)
    if (.not.same_set) return
    do i = 1, size(a)
      if (count(b == a(i)) /= 1 .or. count(a == a(i)) /= 1) then
        same_set = .false.; return
      end if
    end do
  end function
end module verify_check_util
F90EOF
cat > "$SCRATCH/tests/test_builder.F90" <<'F90EOF'
program test_builder
  use kinds, only: r8
  use unstr_mesh_type
  use bndry_face_group_builder_type
  use bndry_face_func_type
  use bndry_face_vfunc_type
  use scalar_func_class
  use vector_func_class
  use scalar_func_factories, only: alloc_const_scalar_func
  use vector_func_factories, only: alloc_const_vector_func
  use verify_mesh_fixture
  use verify_check_util
  use truchas_logging_services
  use truchas_env, only: prefix
  implicit none
  type(unstr_mesh), target :: mesh
  type(bndry_face_group_builder) :: b
  type(bndry_face_func) :: sf
  type(bndry_face_vfunc) :: vf
  class(scalar_func), allocatable :: s
  class(vector_func), allocatable :: v
  integer :: stat, ngroup, j
  integer, allocatable :: xgroup(:), idx(:)
  character(:), allocatable :: errmsg

  prefix = 'verify'
  call TLS_initialize
  call build_mesh(mesh)

  !! Builder, default: interior faces rejected with stat 2
  call b%init(mesh)
  call b%add_face_group([10], stat, errmsg)
  call check(stat == 0, 'builder default: boundary set accepted')
  call b%add_face_group([20], stat, errmsg)
  call check(stat == 2, 'builder default: interior set rejected with stat=2')
  call b%add_face_group([40], stat, errmsg)
  call check(stat == 0, 'builder default: later boundary set still accepted')
  call b%get_face_groups(ngroup, xgroup, idx)
  call check(ngroup == 2, 'builder default: 2 groups defined')
  if (ngroup == 2) then
    call check(same_set(idx(xgroup(1):xgroup(2)-1), [1]), 'builder default: group 1 faces')
    call check(same_set(idx(xgroup(2):xgroup(3)-1), [(j,j=5,16)]), 'builder default: group 2 faces')
  end if

  !! Builder, explicit bndry_only=.true.
  call b%init(mesh, bndry_only=.true.)
  call b%add_face_group([30, 20], stat, errmsg)
  call check(stat == 2, 'builder bndry_only=T: mixed set rejected with stat=2')
  call b%add_face_group([50], stat, errmsg)
  call check(stat == 2, 'builder bndry_only=T: interior set rejected with stat=2')

  !! Builder, bndry_only=.false.
  call b%init(mesh, bndry_only=.false.)
  call b%add_face_group([20], stat, errmsg)
  call check(stat == 0, 'builder bndry_only=F: interior set accepted')
  call b%add_face_group([30, 10], stat, errmsg)
  call check(stat == 0, 'builder bndry_only=F: boundary sets accepted')
  call b%add_face_group([50], stat, errmsg)
  call check(stat == 1, 'builder bndry_only=F: overlapping set rejected with stat=1')
  call b%add_face_group([99], stat, errmsg)
  call check(stat /= 0, 'builder bndry_only=F: unknown set id rejected')
  call b%get_face_groups(ngroup, xgroup, idx)
  call check(ngroup == 2, 'builder bndry_only=F: 2 groups defined')
  if (ngroup == 2) then
    call check(same_set(idx(xgroup(1):xgroup(2)-1), [2,3]), 'builder bndry_only=F: group 1 = interior faces')
    call check(same_set(idx(xgroup(2):xgroup(3)-1), [1,4]), 'builder bndry_only=F: group 2 faces')
  end if

  !! Re-init resets state to default after a bndry_only=.false. init
  call b%init(mesh)
  call b%add_face_group([50], stat, errmsg)
  call check(stat == 2, 'builder re-init default after F: interior rejected')

  !! bndry_face_func default
  call sf%init(mesh)
  call alloc_const_scalar_func(s, 1.0_r8)
  call sf%add(s, [20], stat, errmsg)
  call check(stat /= 0, 'bndry_face_func default: interior set rejected')

  call sf%init(mesh, bndry_only=.true.)
  call alloc_const_scalar_func(s, 1.0_r8)
  call sf%add(s, [50], stat, errmsg)
  call check(stat /= 0, 'bndry_face_func bndry_only=T: interior set rejected')

  !! bndry_face_func bndry_only=.false.
  call sf%init(mesh, bndry_only=.false.)
  call alloc_const_scalar_func(s, 7.0_r8)
  call sf%add(s, [20], stat, errmsg)
  call check(stat == 0, 'bndry_face_func bndry_only=F: interior set accepted')
  call alloc_const_scalar_func(s, 3.0_r8)
  call sf%add(s, [30], stat, errmsg)
  call check(stat == 0, 'bndry_face_func bndry_only=F: boundary set accepted')
  call alloc_const_scalar_func(s, 3.0_r8)
  call sf%add(s, [50], stat, errmsg)
  call check(stat /= 0, 'bndry_face_func bndry_only=F: overlapping set rejected')
  call sf%add_complete
  call sf%compute(0.0_r8)
  call check(same_set(sf%index, [2,3,4]), 'bndry_face_func bndry_only=F: index = faces 2,3,4')
  if (size(sf%index) == 3 .and. size(sf%value) == 3) then
    do j = 1, 3
      if (sf%index(j) == 4) then
        call check(abs(sf%value(j)-3.0_r8) < 1e-12_r8, 'bndry_face_func: boundary face value')
      else
        call check(abs(sf%value(j)-7.0_r8) < 1e-12_r8, 'bndry_face_func: interior face value')
      end if
    end do
  end if

  !! bndry_face_vfunc default
  call vf%init(mesh)
  call alloc_const_vector_func(v, [1.0_r8, 2.0_r8, 3.0_r8])
  call vf%add(v, [20], stat, errmsg)
  call check(stat /= 0, 'bndry_face_vfunc default: interior set rejected')

  call vf%init(mesh, bndry_only=.true.)
  call alloc_const_vector_func(v, [1.0_r8, 2.0_r8, 3.0_r8])
  call vf%add(v, [50], stat, errmsg)
  call check(stat /= 0, 'bndry_face_vfunc bndry_only=T: interior set rejected')

  !! bndry_face_vfunc bndry_only=.false.
  call vf%init(mesh, bndry_only=.false.)
  call alloc_const_vector_func(v, [1.0_r8, 2.0_r8, 3.0_r8])
  call vf%add(v, [50], stat, errmsg)
  call check(stat == 0, 'bndry_face_vfunc bndry_only=F: interior set accepted')
  call alloc_const_vector_func(v, [4.0_r8, 5.0_r8, 6.0_r8])
  call vf%add(v, [10], stat, errmsg)
  call check(stat == 0, 'bndry_face_vfunc bndry_only=F: boundary set accepted')
  call vf%add_complete
  call vf%compute(0.0_r8)
  call check(same_set(vf%index, [1,3]), 'bndry_face_vfunc bndry_only=F: index = faces 1,3')
  if (size(vf%index) == 2) then
    do j = 1, 2
      if (vf%index(j) == 3) then
        call check(all(abs(vf%value(1:3,j)-[1.0_r8,2.0_r8,3.0_r8]) < 1e-12_r8), 'bndry_face_vfunc: interior face value')
      else
        call check(all(abs(vf%value(1:3,j)-[4.0_r8,5.0_r8,6.0_r8]) < 1e-12_r8), 'bndry_face_vfunc: boundary face value')
      end if
    end do
  end if

  call finish()
end program
F90EOF
cat > "$SCRATCH/tests/test_factory.F90" <<'F90EOF'
program test_factory
  use kinds, only: r8
  use unstr_mesh_type
  use parameter_list_type
  use flow_bc_factory_type
  use bndry_func_class
  use bndry_vfunc_class
  use verify_mesh_fixture
  use verify_check_util
  use truchas_logging_services
  use truchas_env, only: prefix
  implicit none
  type(unstr_mesh), target :: mesh
  type(parameter_list), target :: params
  type(parameter_list), pointer :: pl
  type(flow_bc_factory) :: fac
  class(bndry_func), allocatable :: sbc
  class(bndry_vfunc), allocatable :: vbc
  integer :: j

  prefix = 'verify'
  call TLS_initialize
  call build_mesh(mesh)

  pl => params%sublist('vel-interior')
  call pl%set('condition', 'velocity dirichlet')
  call pl%set('face sets', [20])
  call pl%set('data', [1.0_r8, 2.0_r8, 3.0_r8])
  pl => params%sublist('vel-bndry')
  call pl%set('condition', 'velocity dirichlet')
  call pl%set('face sets', [30])
  call pl%set('data', [4.0_r8, 5.0_r8, 6.0_r8])
  pl => params%sublist('p-bndry')
  call pl%set('condition', 'pressure dirichlet')
  call pl%set('face sets', [10])
  call pl%set('data', 2.5_r8)

  call fac%init(mesh, params)
  call fac%alloc_vector_bc([character(len=32) :: 'velocity dirichlet', 'no slip'], vbc, default=0.0_r8)
  call check(allocated(vbc), 'factory: velocity dirichlet bc allocated')
  call check(same_set(vbc%index, [2,3,4]), 'factory: velocity dirichlet includes interior faces 2,3 and boundary face 4')
  call vbc%compute(0.0_r8)
  if (size(vbc%index) == 3) then
    do j = 1, 3
      if (vbc%index(j) == 4) then
        call check(all(abs(vbc%value(1:3,j)-[4.0_r8,5.0_r8,6.0_r8]) < 1e-12_r8), 'factory: boundary velocity value')
      else
        call check(all(abs(vbc%value(1:3,j)-[1.0_r8,2.0_r8,3.0_r8]) < 1e-12_r8), 'factory: interior velocity value')
      end if
    end do
  end if
  call fac%alloc_scalar_bc(['pressure dirichlet'], sbc)
  call check(same_set(sbc%index, [1]), 'factory: pressure dirichlet boundary-only case')

  !! Pressure Dirichlet on an interior face set
  call build_params_p_interior()
  call fac%init(mesh, params)
  call fac%alloc_scalar_bc(['pressure dirichlet'], sbc)
  call check(same_set(sbc%index, [3, 1]), 'factory: pressure dirichlet includes interior face 3')
  call sbc%compute(0.0_r8)
  if (size(sbc%index) == 2) then
    do j = 1, 2
      if (sbc%index(j) == 3) then
        call check(abs(sbc%value(j)-9.0_r8) < 1e-12_r8, 'factory: interior pressure value')
      else
        call check(abs(sbc%value(j)-2.5_r8) < 1e-12_r8, 'factory: boundary pressure value')
      end if
    end do
  end if

  call finish()
contains
  subroutine build_params_p_interior()
    type(parameter_list), pointer :: q
    q => params%sublist('p-interior')
    call q%set('condition', 'pressure dirichlet')
    call q%set('face sets', [50])
    call q%set('data', 9.0_r8)
  end subroutine
end program
F90EOF
cat > "$SCRATCH/tests/test_prediction.F90" <<'F90EOF'
module verify_simple_bfuncs
  use kinds, only: r8
  use bndry_func_class
  use bndry_vfunc_class
  implicit none
  type, extends(bndry_vfunc) :: fixed_vfunc
  contains
    procedure :: compute => fv_compute
  end type
  type, extends(bndry_func) :: fixed_func
  contains
    procedure :: compute => fs_compute
  end type
contains
  subroutine fv_compute(this, t)
    class(fixed_vfunc), intent(inout) :: this
    real(r8), intent(in) :: t
  end subroutine
  subroutine fs_compute(this, t)
    class(fixed_func), intent(inout) :: this
    real(r8), intent(in) :: t
  end subroutine
end module verify_simple_bfuncs

program test_prediction
  use kinds, only: r8
  use unstr_mesh_type
  use flow_prediction_type
  use flow_bc_type
  use flow_props_type
  use verify_simple_bfuncs
  use verify_mesh_fixture
  use verify_check_util
  use truchas_logging_services
  use truchas_env, only: prefix
  implicit none
  type(unstr_mesh), target :: mesh
  type(flow_bc), target :: bc
  type(flow_prediction) :: fp
  type(flow_props) :: props
  type(fixed_vfunc), allocatable :: vbf
  type(fixed_func), allocatable :: pbf
  real(r8) :: vel_cc(3,3), vel_fn(16), flux(1,18), expect(3,3)

  prefix = 'verify'
  call TLS_initialize
  call build_mesh(mesh)

  !! Velocity Dirichlet data on interior faces 2,3 and boundary face 1
  allocate(vbf)
  vbf%index = [2, 1, 3]
  allocate(vbf%value(3,3))
  vbf%value(:,1) = [1.0_r8, 2.0_r8, 3.0_r8]
  vbf%value(:,2) = [4.0_r8, 5.0_r8, 6.0_r8]
  vbf%value(:,3) = [1.0_r8, 2.0_r8, 3.0_r8]
  call move_alloc(vbf, bc%v_dirichlet)

  allocate(pbf)
  allocate(pbf%index(0), pbf%value(0))
  call move_alloc(pbf, bc%p_dirichlet)

  fp%mesh => mesh
  fp%bc => bc
  allocate(fp%rhs(3,mesh%ncell))
  fp%rhs = 0.0_r8
  props%density = [2.0_r8]

  vel_cc(:,1) = [100.0_r8, 200.0_r8, 300.0_r8]
  vel_cc(:,2) = [10.0_r8, 20.0_r8, 30.0_r8]
  vel_cc(:,3) = [-7.0_r8, 8.0_r8, -9.0_r8]
  vel_fn = 0.0_r8
  flux = 0.0_r8
  flux(1,1) = -0.5_r8    ! cell 1, face 1 (boundary x=0): inflow
  flux(1,2) = -0.25_r8   ! cell 1, face 2 (interior): inflow from cell 2
  flux(1,7) =  0.25_r8   ! cell 2, face 2: outflow to cell 1
  flux(1,8) = -0.125_r8  ! cell 2, face 3 (interior): inflow from cell 3
  flux(1,13) = 0.125_r8  ! cell 3, face 3: outflow to cell 2
  flux(1,14) = 0.375_r8  ! cell 3, face 4 (boundary x=3): outflow

  call fp%accumulate_rhs_momentum(props, vel_cc, vel_fn, flux)

  expect(:,1) = -vel_cc(:,2)*(-0.25_r8*2) - [4.0_r8,5.0_r8,6.0_r8]*(-0.5_r8*2)
  expect(:,2) = -vel_cc(:,2)*(0.25_r8*2) - vel_cc(:,3)*(-0.125_r8*2)
  expect(:,3) = -vel_cc(:,3)*(0.125_r8*2) - vel_cc(:,3)*(0.375_r8*2)
  write(*,'(a,9es14.6)') 'rhs   =', fp%rhs
  write(*,'(a,9es14.6)') 'expect=', expect
  call check(all(abs(fp%rhs - expect) < 1e-10_r8), 'prediction: interior velocity-dirichlet faces add no momentum flux')

  call finish()
end program
F90EOF

# ---- serial PGSLib from the tree ----
cat > "$SCRATCH/pgsw/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.5)
project(W C Fortran)
add_subdirectory("$SRC/src/packages/pgslib" pgslib)
EOF
( cd "$SCRATCH/pgsb" && cmake -G Ninja -DCMAKE_Fortran_COMPILER=$FC -DCMAKE_C_COMPILER=$CC \
    -DENABLE_MPI=OFF -DBUILD_SHARED_LIBS=OFF "$SCRATCH/pgsw" > cfg.log 2>&1 && ninja > build.log 2>&1 ) \
  || { tail -30 "$SCRATCH/pgsb/cfg.log" "$SCRATCH/pgsb/build.log" 2>/dev/null; fail "PGSLib build failed"; }
PGSINC="$SCRATCH/pgsb/pgslib/include"
PGSLIBS="$SCRATCH/pgsb/pgslib/src/interface/libpgslib_fe.a $SCRATCH/pgsb/pgslib/src/serial-src/libpgslib-ser.a"

# ---- Truchas modules (dependency-ordered) ----
cd "$SCRATCH/obj"
python3 "$SCRATCH/order.py" "$T" flow_prediction_type flow_bc_factory_type \
    bndry_face_func_type bndry_face_vfunc_type bndry_face_group_builder_type > files \
  || fail "could not resolve module dependencies"

INC="-I$PGSINC -I$TPL/lib -I$T/utilities -I$T/distributed_mesh -I$T/solver -I$T/flow -I$T/mesh_functions"
FF="-cpp -O0 -fimplicit-none -ffree-line-length-none -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DENABLE_DYNAMIC_LOADING"

OBJS=""
while read -r f; do
  b=$(basename "$f" .F90)
  src="$f"
  if [[ $b == algebraic_turb_model_type ]]; then
    # petaca in the image requires the default= keyword for defaulted get
    sed -E "s/(%get\('[^']*', *[^,()]*), *([0-9.]+_r8)\)/\1, default=\2)/" "$f" > "./$b.F90"; src="./$b.F90"
  fi
  if ! $FC $FF $INC -c "$src" -o "$b.o" > "$b.err" 2>&1; then
    cat "$b.err" | head -40
    fail "compilation of $f failed"
  fi
  OBJS="$OBJS $b.o"
done < files
$FC $FF $INC -c "$T/utilities/f90_assert.F90" -o f90_assert.o > /dev/null 2>&1 || fail "f90_assert compile failed"
MPIINC=/usr/lib/x86_64-linux-gnu/openmpi/include
for c in utilities/make_directory.c solver/hypre_ext.c truchasio/scorpio_ext.c; do
  $CC -c -w -I"$TPL/include" -I$MPIINC "$T/$c" -o "$(basename $c .c)_c.o" > /dev/null 2>&1 || fail "C compile of $c failed"
done
COBJS="f90_assert.o make_directory_c.o hypre_ext_c.o scorpio_ext_c.o"
LIBS="$PGSLIBS -L$TPL/lib -Wl,-rpath,$TPL/lib -lpetaca -lHYPRE -lscorpio -ltruchas-hdf5 -lyajl -ldl -L/usr/lib/x86_64-linux-gnu/openmpi/lib -lmpi"

for t in mesh_fixture check_util; do
  $FC $FF $INC -c "$SCRATCH/tests/$t.F90" -o "t_$t.o" > "t_$t.err" 2>&1 || { cat "t_$t.err"; fail "test support $t failed to compile"; }
done

status=0
for t in test_builder test_factory test_prediction; do
  echo "=== $t"
  if ! $FC $FF $INC -c "$SCRATCH/tests/$t.F90" -o "t_$t.o" > "t_$t.err" 2>&1; then
    head -30 "t_$t.err"; echo "verify: $t failed to compile"; status=1; continue
  fi
  if ! $FC -o "$t" "t_$t.o" t_mesh_fixture.o t_check_util.o $OBJS $COBJS $LIBS > "l_$t.err" 2>&1; then
    head -30 "l_$t.err"; echo "verify: $t failed to link"; status=1; continue
  fi
  mkdir -p "run_$t"
  if ! ( cd "run_$t" && timeout 120 "../$t" ); then
    echo "verify: $t reported failures"; status=1
  fi
done

if [[ $status -ne 0 ]]; then echo FAIL; exit 1; fi
echo PASS
exit 0
