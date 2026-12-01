#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
command -v $FC >/dev/null 2>&1 || fail "no gfortran"

DRV="$SRC/src/truchas/physics/volume_tracking/vtrack_driver.F90"
DECK="$SRC/test/gap-rad-flow/gap-rad-flow.inp"
[[ -f $DRV ]] || fail "missing $DRV"
[[ -f $DECK ]] || fail "missing $DECK"

# ---------------------------------------------------------------- deck check
python3 - "$DECK" <<'PY' || fail "gap-rad-flow.inp: FLOW namelist does not set track_interfaces = .false."
import re, sys
txt = open(sys.argv[1]).read()
# strip Fortran namelist comments
lines = [l.split('!')[0] for l in txt.splitlines()]
in_flow = False; val = None
for l in lines:
    s = l.strip()
    if not in_flow:
        if re.match(r'^&flow\b', s, re.I):
            in_flow = True; s = s[5:]
        else:
            continue
    if in_flow:
        end = '/' in s
        body = s.split('/')[0]
        for m in re.finditer(r'\btrack_interfaces\s*=\s*([^\s,]+)', body, re.I):
            val = m.group(1).lower()
        if end:
            break
ok = val is not None and re.match(r'^\.?f', val) is not None
sys.exit(0 if ok else 1)
PY

# ---------------------------------------------------------------- stubs
W="$SCRATCH/w"; mkdir -p "$W"; cd "$W"
cat > f90_assert.fpp <<'EOF'

#ifdef NDEBUG
# define ASSERT(x) !! assert( x )
#else
# define ASSERT(x) if(.not.(x)) call f90_assert(__FILE__,__LINE__)
#endif

#define INSIST(x) if(.not.(x)) call f90_assert(__FILE__,__LINE__)
EOF

cat > stubs.F90 <<'EOF'
subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  print *, 'ASSERTION FAILED: ', file, line
  error stop 3
end subroutine

module kinds
  integer, parameter :: r8 = selected_real_kind(15)
  integer, parameter :: i8 = selected_int_kind(18)
end module

module constants_module
  use kinds
  real(r8), parameter :: zero = 0.0_r8, one = 1.0_r8, half = 0.5_r8
end module

module truchas_logging_services
contains
  subroutine TLS_info(msg)
    character(*), intent(in) :: msg
  end subroutine
  subroutine TLS_fatal(msg)
    character(*), intent(in) :: msg
    print *, msg
    error stop 4
  end subroutine
  subroutine TLS_warn(msg)
    character(*), intent(in) :: msg
  end subroutine
end module

module truchas_timers
contains
  subroutine start_timer(name)
    character(*), intent(in) :: name
  end subroutine
  subroutine stop_timer(name)
    character(*), intent(in) :: name
  end subroutine
end module

module index_partitioning
  use kinds
  type, public :: ip_desc
    integer :: dummy = 0
  end type
  interface gather_boundary
    module procedure gb_r1, gb_r2, gb_i1
  end interface
contains
  subroutine gb_r1(ip, a)
    type(ip_desc), intent(in) :: ip
    real(r8), intent(inout) :: a(:)
  end subroutine
  subroutine gb_r2(ip, a)
    type(ip_desc), intent(in) :: ip
    real(r8), intent(inout) :: a(:,:)
  end subroutine
  subroutine gb_i1(ip, a)
    type(ip_desc), intent(in) :: ip
    integer, intent(inout) :: a(:)
  end subroutine
end module

module unstr_mesh_type
  use kinds
  use index_partitioning
  type, public :: unstr_mesh
    integer :: nnode=0, nface=0, ncell=0
    integer :: nnode_onP=0, nface_onP=0, ncell_onP=0
    integer, allocatable :: xcface(:), cface(:), cfpar(:), fcell(:,:)
    real(r8), allocatable :: area(:), volume(:)
    type(ip_desc) :: node_ip, face_ip, cell_ip
  end type
end module

module mesh_manager
  use unstr_mesh_type
  type(unstr_mesh), target, save :: the_mesh
contains
  function unstr_mesh_ptr(name)
    character(*), intent(in) :: name
    type(unstr_mesh), pointer :: unstr_mesh_ptr
    unstr_mesh_ptr => the_mesh
  end function
end module

module parameter_list_type
  type, public :: parameter_list
    logical :: track = .false.
  contains
    procedure :: get_logical
    generic :: get => get_logical
  end type
contains
  subroutine get_logical(this, name, value, default, stat, errmsg)
    class(parameter_list), intent(inout) :: this
    character(*), intent(in) :: name
    logical, intent(out) :: value
    logical, intent(in), optional :: default
    integer, intent(out), optional :: stat
    character(:), allocatable, intent(out), optional :: errmsg
    if (name /= 'track_interfaces') error stop 5
    value = this%track
    if (present(stat)) stat = 0
  end subroutine
end module

module parameter_module
  integer, parameter :: maxmat = 64
  integer, save :: nmat = 0
end module

module property_data_module
  use parameter_module, only: maxmat
  logical, save :: isImmobile(maxmat) = .false.
end module

module material_interop
  integer, save :: void_material_index = 0
end module

module matl_utilities
  use kinds
  real(r8), allocatable, save :: matl_vof(:,:)
  integer, save :: nset = 0
contains
  subroutine matl_get_vof(vof)
    real(r8), intent(inout) :: vof(:,:)
    vof = matl_vof
  end subroutine
  subroutine matl_set_vof(vof)
    real(r8), intent(in) :: vof(:,:)
    matl_vof = vof
    nset = nset + 1
  end subroutine
end module

module volume_tracker_type
  use kinds
  use unstr_mesh_type
  use parameter_list_type
  type, public :: volume_tracker
    integer :: dummy = 0
  contains
    procedure :: init
    procedure :: flux_volumes
  end type
contains
  subroutine init(this, mesh, nrealfluid, nfluid, nmat, liq_matid, params)
    class(volume_tracker), intent(out) :: this
    type(unstr_mesh), intent(in), target :: mesh
    integer, intent(in) :: nrealfluid, nfluid, nmat, liq_matid(:)
    type(parameter_list), intent(inout) :: params
  end subroutine
  subroutine flux_volumes(this, vel, vof_n, vof, flux_vol, fluids, void, dt)
    class(volume_tracker), intent(inout) :: this
    real(r8), intent(in) :: vel(:), vof_n(:,:), dt
    real(r8), intent(out) :: flux_vol(:,:), vof(:,:)
    integer, intent(in) :: fluids, void
    print *, 'tracked branch called unexpectedly'
    error stop 6
  end subroutine
end module
EOF

cat > harness.F90 <<'EOF'
program harness
  use kinds
  use mesh_manager
  use parameter_list_type
  use parameter_module, only: nmat
  use property_data_module, only: isImmobile
  use material_interop, only: void_material_index
  use matl_utilities, only: matl_vof, nset
  use vtrack_driver
  implicit none

  integer :: scenario, nfail
  nfail = 0
  ! scenario 1: solid(1), fluid(2), void(3)
  call run(3, [.true., .false., .false.], 3, 1)
  ! scenario 2: fluid(1), solid(2), fluid(3), void(4), solid(5)
  call run(5, [.false., .true., .false., .false., .true.], 4, 2)
  ! scenario 3: fluid(1), void(2), solid(3)  (no-void-first ordering)
  call run(3, [.false., .false., .true.], 2, 3)
  if (nfail > 0) then
    print *, 'HARNESS: FAILURES =', nfail
    error stop 1
  end if
  print *, 'HARNESS OK'

contains

  subroutine run(nm, immob, ivoid, seed)
    integer, intent(in) :: nm, ivoid, seed
    logical, intent(in) :: immob(:)
    integer, parameter :: N = 6
    type(parameter_list) :: params
    real(r8), pointer :: fvo(:,:), fv(:,:)
    real(r8), allocatable :: vel_fn(:), fluxvel(:), expflux(:,:), expo(:,:), vof0(:,:)
    integer, allocatable :: liq(:), sol(:)
    integer :: i, j, k, m, f0, f1, nliq, nsol, step, d, nf, nv, ns
    real(r8) :: dt, sumsolid, x

    nmat = nm
    isImmobile = .false.
    isImmobile(:nm) = immob
    void_material_index = ivoid

    ! 1D chain mesh: N cells, N+1 faces, face k between cells k-1 and k
    associate (ms => the_mesh)
      if (allocated(ms%xcface)) deallocate(ms%xcface, ms%cface, ms%cfpar, ms%fcell, ms%area, ms%volume)
      ms%ncell = N; ms%ncell_onP = N; ms%nface = N+1; ms%nface_onP = N+1
      allocate(ms%xcface(N+1), ms%cface(2*N), ms%cfpar(N), ms%fcell(2,N+1), ms%area(N+1), ms%volume(N))
      do i = 1, N
        ms%xcface(i) = 2*i-1
        ms%cface(2*i-1) = i
        ms%cface(2*i) = i+1
        ms%cfpar(i) = 0
        if (i > 1) ms%cfpar(i) = ibset(0, 1)  ! local face 1 (left) inward
      end do
      ms%xcface(N+1) = 2*N+1
      ms%fcell = 0
      ms%fcell(1,1) = 1
      do k = 2, N
        ms%fcell(1,k) = k-1; ms%fcell(2,k) = k
      end do
      ms%fcell(1,N+1) = N
      do k = 1, N+1
        ms%area(k) = 0.5_r8 + 0.1_r8*k
      end do
      ms%volume = 1.0_r8
    end associate

    nliq = 0; nsol = 0
    allocate(liq(0), sol(0))
    do m = 1, nm
      if (m == ivoid) cycle
      if (.not.immob(m)) liq = [liq, m]
    end do
    liq = [liq, ivoid]
    do m = 1, nm
      if (immob(m)) sol = [sol, m]
    end do
    nliq = size(liq); nsol = size(sol)
    nv = 1; nf = nliq - 1; ns = merge(1, 0, nsol > 0)

    ! material vofs: solid fraction fixed per cell, fluids random-ish
    allocate(matl_vof(nm, N), vof0(nm, N))
    call fill(0, seed)
    vof0 = matl_vof

    params%track = .false.
    call vtrack_driver_init(params)

    allocate(vel_fn(N+1), fluxvel(2*N))
    do step = 1, 3
      do k = 1, N+1
        vel_fn(k) = 0.3_r8*sin(1.7_r8*k + 0.9_r8*step + seed)
      end do
      dt = 0.05_r8 * step
      if (step > 1) call fill(step, seed)
      vof0 = matl_vof

      call vtrack_update(1.0_r8, dt, vel_fn)

      fvo => vtrack_vof_view()
      fv => vtrack_flux_vol_view()

      if (size(fvo,1) /= nliq + ns) call bad('fvof shape', scenario_id(seed))
      if (size(fv,1) < nliq) call bad('flux_vol shape', scenario_id(seed))
      if (size(fv,2) /= 2*N) call bad('flux_vol cols', scenario_id(seed))

      ! expected flux velocities (outward wrt cell)
      do i = 1, N
        do j = 2*i-1, 2*i
          k = the_mesh%cface(j)
          if (btest(the_mesh%cfpar(i), 1+j-(2*i-1))) then
            fluxvel(j) = -vel_fn(k)
          else
            fluxvel(j) = vel_fn(k)
          end if
        end do
      end do

      allocate(expflux(nliq, 2*N), expo(nliq, N))
      do i = 1, N
        do j = 2*i-1, 2*i
          k = the_mesh%cface(j)
          if (fluxvel(j) > 0 .or. the_mesh%fcell(2,k) == 0) then
            d = the_mesh%fcell(1,k)
          else
            d = the_mesh%fcell(2,k)
          end if
          do m = 1, nliq
            expflux(m,j) = fluxvel(j)*the_mesh%area(k)*dt*vof0(liq(m),d)
          end do
        end do
      end do
      do i = 1, N
        do m = 1, nliq
          expo(m,i) = vof0(liq(m),i) + expflux(m,2*i-1) + expflux(m,2*i)
        end do
      end do

      do j = 1, 2*N
        do m = 1, nliq
          if (abs(fv(m,j) - expflux(m,j)) > 1.0e-12_r8) call bad('flux_vol value', scenario_id(seed))
        end do
      end do
      do i = 1, N
        do m = 1, nliq
          if (abs(fvo(m,i) - expo(m,i)) > 1.0e-12_r8) call bad('fvof_o fluid value', scenario_id(seed))
          if (abs(matl_vof(liq(m),i) - expo(m,i)) > 1.0e-12_r8) call bad('material vof fluid', scenario_id(seed))
        end do
        if (ns > 0) then
          sumsolid = sum(vof0(sol,i))
          if (abs(fvo(nliq+1,i) - sumsolid) > 1.0e-12_r8) call bad('fvof_o solid value', scenario_id(seed))
          do m = 1, nsol
            if (abs(matl_vof(sol(m),i) - vof0(sol(m),i)) > 1.0e-14_r8) call bad('material vof solid', scenario_id(seed))
          end do
        end if
      end do
      deallocate(expflux, expo)
    end do

    call vtrack_driver_final
    deallocate(matl_vof, vof0)
  end subroutine

  subroutine fill(step, seed)
    integer, intent(in) :: step, seed
    integer :: i, m
    real(r8) :: s, w(size(matl_vof,1)), solidfrac
    do i = 1, size(matl_vof,2)
      solidfrac = 0.15_r8 + 0.1_r8*mod(i,3)   ! fixed over steps
      do m = 1, size(matl_vof,1)
        w(m) = 1.0_r8 + 0.5_r8*sin(0.7_r8*i*m + 0.3_r8*step + seed)
      end do
      s = 0.0_r8
      do m = 1, size(matl_vof,1)
        if (.not.isImmobile(m)) s = s + w(m)
      end do
      do m = 1, size(matl_vof,1)
        if (isImmobile(m)) then
          matl_vof(m,i) = solidfrac / count(isImmobile(:size(matl_vof,1)))
        else
          matl_vof(m,i) = (1.0_r8 - solidfrac) * w(m) / s
        end if
      end do
    end do
  end subroutine

  integer function scenario_id(s)
    integer, intent(in) :: s
    scenario_id = s
  end function

  subroutine bad(what, s)
    character(*), intent(in) :: what
    integer, intent(in) :: s
    if (nfail < 20) print *, 'MISMATCH scenario', s, ': ', what
    nfail = nfail + 1
  end subroutine

end program
EOF

cp "$DRV" vtrack_driver.F90
FFLAGS="-cpp -DNDEBUG -I. -ffree-line-length-none -fcheck=all -g -O0"
$FC $FFLAGS -c stubs.F90 > build.log 2>&1 || { cat build.log; fail "stub compile failed"; }
$FC $FFLAGS -c vtrack_driver.F90 >> build.log 2>&1 || { cat build.log; fail "vtrack_driver.F90 does not compile against its original dependencies"; }
$FC $FFLAGS -c harness.F90 >> build.log 2>&1 || { cat build.log; fail "harness compile failed (public interface changed?)"; }
$FC $FFLAGS -o harness stubs.o vtrack_driver.o harness.o >> build.log 2>&1 || { cat build.log; fail "link failed"; }

if timeout 60 ./harness > run.log 2>&1 && grep -q 'HARNESS OK' run.log; then
  cat run.log
else
  cat run.log
  fail "untracked advection branch produced wrong results or a runtime error"
fi

echo PASS
exit 0
