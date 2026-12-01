#!/bin/bash
# Hidden verifier: hypre_hybrid solve must report non-convergence based on the
# final relative residual norm vs. 'rel-tol', with the norm always available.
set -uo pipefail
WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$WS/src/truchas/solver" ]]; then ROOT="$WS"
elif [[ -d "$WS/truchas/src/truchas/solver" ]]; then ROOT="$WS/truchas"
else echo "cannot locate Truchas source under $WS"; echo FAIL; exit 1; fi
S="$ROOT/src/truchas"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
cd "$SCRATCH"
export OMPI_FC=${OMPI_FC:-gfortran-11} OMPI_CC=${OMPI_CC:-gcc-11}
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}

fail() { echo "$1"; echo FAIL; exit 1; }

# ---- serial stand-in for the parallel index partitioning module ----
cat > ip_stub.F90 <<'EOF'
module index_partitioning
  implicit none
  private
  type, public :: ip_desc
    integer :: n = 0
  contains
    procedure :: init => ip_init
    procedure :: onP_size
    procedure :: offP_size
    procedure :: local_size
    procedure :: global_size
    procedure :: first_index
    procedure :: last_index
    procedure :: global_index
    procedure :: defined => ip_defined
  end type
contains
  subroutine ip_init(this, n)
    class(ip_desc), intent(out) :: this
    integer, intent(in) :: n
    this%n = n
  end subroutine
  pure integer function onP_size(this)
    class(ip_desc), intent(in) :: this
    onP_size = this%n
  end function
  pure integer function offP_size(this)
    class(ip_desc), intent(in) :: this
    offP_size = 0
  end function
  pure integer function local_size(this)
    class(ip_desc), intent(in) :: this
    local_size = this%n
  end function
  pure integer function global_size(this)
    class(ip_desc), intent(in) :: this
    global_size = this%n
  end function
  pure integer function first_index(this)
    class(ip_desc), intent(in) :: this
    first_index = 1
  end function
  pure integer function last_index(this)
    class(ip_desc), intent(in) :: this
    last_index = this%n
  end function
  elemental integer function global_index(this, n)
    class(ip_desc), intent(in) :: this
    integer, intent(in) :: n
    global_index = n
  end function
  logical function ip_defined(this)
    class(ip_desc), intent(in) :: this
    ip_defined = this%n > 0
  end function
end module
EOF

cat > assert_stub.F90 <<'EOF'
subroutine f90_assert(file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'ASSERTION FAILED: ', file, ':', line
  error stop 3
end subroutine
EOF

cat > drv.F90 <<'EOF'
program drv
  use mpi
  use iso_c_binding, only: c_int
  use kinds, only: r8
  use index_partitioning
  use pcsr_matrix_type
  use hypre_hybrid_type
  use parameter_list_type
  implicit none
  interface
    integer(c_int) function hypre_init() bind(c,name='HYPRE_Initialize')
      import c_int
    end function
  end interface
  integer :: ierr, nx, ny, nz, status
  real(r8) :: a
  call MPI_Init(ierr)
  ierr = hypre_init()
  status = 0
  ! name, a, method, rel-tol, abs-tol, max-ds, max-amg, logging(-1=unset), expect_fail
  call run('conv_cg_nolog',   1.0_r8,    'cg',       1.0e-8_r8,  0.0_r8, 50, 10, -1, .false.)
  call run('conv_cg_amg_log0',1.0e-4_r8, 'cg',       1.0e-8_r8,  0.0_r8, 50, 10,  0, .false.)
  call run('conv_cg_log1',    1.0_r8,    'cg',       1.0e-8_r8,  0.0_r8, 50, 10,  1, .false.)
  call run('conv_gmres_nolog',1.0e-4_r8, 'gmres',    1.0e-6_r8,  0.0_r8, 50, 10, -1, .false.)
  call run('itmax_cg_log0',   1.0e-4_r8, 'cg',       1.0e-12_r8, 0.0_r8,  3,  2,  0, .true.)
  call run('abstol_cg_log1',  1.0_r8,    'cg',       1.0e-12_r8, 1.0e-2_r8, 50, 10,  1, .true.)
  call run('abstol_cg_log0',  1.0_r8,    'cg',       1.0e-12_r8, 1.0e-2_r8, 50, 10,  0, .true.)
  call run('abstol_cg_nolog', 1.0_r8,    'cg',       1.0e-12_r8, 1.0e-2_r8, 50, 10, -1, .true.)
  call run('abstol_gm_nolog', 1.0_r8,    'gmres',    1.0e-12_r8, 1.0e-2_r8, 50, 10, -1, .true.)
  call run('abstol_bi_nolog', 1.0_r8,    'bicgstab', 1.0e-12_r8, 1.0e-2_r8, 50, 10, -1, .true.)
  call MPI_Finalize(ierr)
  if (status == 0) then
    write(*,'(a)') 'DRIVER_OK'
  else
    write(*,'(a)') 'DRIVER_BAD'
  end if
contains
  subroutine run(name, aa, meth, rtol, atol, mds, mamg, logl, expect_fail)
    character(*), intent(in) :: name, meth
    real(r8), intent(in) :: aa, rtol, atol
    integer, intent(in) :: mds, mamg, logl
    logical, intent(in) :: expect_fail
    type(pcsr_matrix), target :: matrix
    type(parameter_list), pointer :: params
    type(hypre_hybrid) :: solver
    real(r8), allocatable :: x(:), b(:)
    integer :: n, stat, nit
    real(r8) :: nrm
    logical :: ok
    a = aa; nx = 13; ny = 17; nz = 19
    allocate(params)
    call params%set('krylov-method', meth)
    call params%set('rel-tol', rtol)
    if (atol > 0) call params%set('abs-tol', atol)
    call params%set('max-ds-iter', mds)
    call params%set('max-amg-iter', mamg)
    if (meth == 'gmres') call params%set('gmres-krylov-dim', 5)
    if (meth == 'cg') call params%set('cg-use-two-norm', .true.)
    if (logl >= 0) call params%set('logging-level', logl)
    call params%set('print-level', 0)
    call create_matrix(matrix)
    call solver%init(matrix, params)
    call solver%setup
    n = nx*ny*nz
    allocate(b(n), x(n))
    call make_rhs(b)
    x = 0.0_r8
    stat = -999
    call solver%solve(b, x, stat)
    nrm = -1.0_r8
    call solver%get_metrics(num_itr=nit, rel_res_norm=nrm)
    if (expect_fail) then
      ok = (stat /= 0) .and. (nrm > rtol) .and. (maxval(abs(x)) > 0.0_r8)
    else
      ok = (stat == 0) .and. (nrm > 0.0_r8) .and. (nrm <= rtol)
    end if
    write(*,'(a,1x,a,a,i0,a,l1,a,i0,a,es12.4,a,l1)') 'CASE', name, ' stat=', stat, &
        ' expect_fail=', expect_fail, ' itr=', nit, ' rel_res_norm=', nrm, ' ok=', ok
    if (.not.ok) status = 1
    deallocate(params)
  end subroutine
  subroutine make_rhs(b)
    real(r8), intent(out) :: b(:)
    integer :: j
    do j = 1, size(b)
      b(j) = cos(0.37_r8*j) + sin(1.91_r8*real(j,r8)*j/size(b))
    end do
  end subroutine
  subroutine create_matrix(matrix)
    type(pcsr_matrix), intent(out) :: matrix
    integer :: ix, iy, iz, j, k, nn(6)
    type(ip_desc), pointer :: row_ip
    type(pcsr_graph), pointer :: graph
    allocate(row_ip); call row_ip%init(nx*ny*nz)
    allocate(graph); call graph%init(row_ip)
    do iz = 0, nz-1; do iy = 0, ny-1; do ix = 0, nx-1
      j = li(ix,iy,iz)
      call graph%add_edge(j, j)
      call graph%add_edge(j, nbrs(ix,iy,iz))
    end do; end do; end do
    call graph%add_complete
    call matrix%init(graph, take_graph=.true.)
    do iz = 0, nz-1; do iy = 0, ny-1; do ix = 0, nx-1
      j = li(ix,iy,iz)
      call matrix%set(j, j, a + 6.0_r8)
      nn = nbrs(ix,iy,iz)
      do k = 1, 6
        call matrix%set(j, nn(k), -1.0_r8)
      end do
    end do; end do; end do
  end subroutine
  function nbrs(ix,iy,iz) result(nn)
    integer, intent(in) :: ix, iy, iz
    integer :: nn(6)
    nn = [li(ix,iy,iz-1), li(ix,iy-1,iz), li(ix-1,iy,iz), li(ix+1,iy,iz), li(ix,iy+1,iz), li(ix,iy,iz+1)]
  end function
  integer function li(ix,iy,iz)
    integer, intent(in) :: ix, iy, iz
    li = 1 + modulo(ix,nx) + nx*(modulo(iy,ny) + ny*modulo(iz,nz))
  end function
end program
EOF

FFLAGS="-cpp -O1 -ffree-line-length-none -I$S/utilities -I$TPL/lib -I$TPL/include"
mpicc -c -I"$TPL/include" "$S/solver/hypre_ext.c" -o hypre_ext.o > build.log 2>&1 || { cat build.log; fail "compile of hypre_ext.c failed"; }
for f in "$S/utilities/kinds.F90" ip_stub.F90 "$S/utilities/integer_set_type.F90" \
         "$S/utilities/graph_type.F90" "$S/solver/pcsr_matrix_type.F90" \
         "$S/solver/hypre_c_binding.F90" "$S/solver/fhypre.F90" \
         "$S/solver/hypre_hybrid_type.F90" assert_stub.F90 drv.F90; do
  mpifort $FFLAGS -c "$f" >> build.log 2>&1 || { cat build.log; fail "compile of $f failed"; }
done
mpifort -o drv ./*.o -L"$TPL/lib" -Wl,-rpath,"$TPL/lib" -lpetaca -lyajl -lHYPRE -llapack -lblas >> build.log 2>&1 \
  || { cat build.log; fail "link failed"; }

timeout 300 mpirun --allow-run-as-root --oversubscribe -np 1 ./drv > run.log 2>&1
rc=$?
grep -E '^CASE|ASSERTION' run.log || true
[[ $rc -eq 0 ]] || { tail -20 run.log; fail "driver exited with code $rc"; }
ncase=$(grep -c '^CASE' run.log || true)
[[ $ncase -eq 10 ]] || fail "expected 10 cases, got $ncase"
grep -q '^DRIVER_OK' run.log || fail "one or more cases failed"
echo PASS
