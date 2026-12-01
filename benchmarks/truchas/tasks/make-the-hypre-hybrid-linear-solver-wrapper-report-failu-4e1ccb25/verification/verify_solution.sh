#!/bin/bash
# Hidden verifier: hypre hybrid solver wrapper must report non-convergence via stat.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
export OMPI_FC="${OMPI_FC:-gfortran-11}"
export OMPI_CC="${OMPI_CC:-gcc-11}"
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
export OMPI_MCA_rmaps_base_oversubscribe=1

T="$SRC/src/truchas"
[[ -f "$T/solver/hypre_hybrid_type.F90" ]] || fail "hypre_hybrid_type.F90 not found under $SRC"

# ---- Build PGSLib (vendored) ----------------------------------------------
PG="$SCRATCH/pgslib"
mkdir -p "$PG"
cmake -S "$SRC/src/packages/pgslib" -B "$PG" -G Ninja -Wno-dev \
  -DENABLE_MPI=ON -DCMAKE_C_COMPILER=mpicc -DCMAKE_Fortran_COMPILER=mpif90 \
  -DCMAKE_BUILD_TYPE=Release > "$SCRATCH/pg_cfg.log" 2>&1 || { tail -30 "$SCRATCH/pg_cfg.log"; fail "pgslib configure failed"; }
cmake --build "$PG" --parallel "$(getconf _NPROCESSORS_ONLN)" > "$SCRATCH/pg_build.log" 2>&1 || { tail -30 "$SCRATCH/pg_build.log"; fail "pgslib build failed"; }

# ---- Compile the solver module closure from the workspace -------------------
B="$SCRATCH/obj"
mkdir -p "$B"
cd "$B"
cat > f90_assert.F90 <<'F90'
subroutine f90_assert (file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(0,'(3a,i0)') 'Assertion failed at ', file, ':', line
  error stop 2
end subroutine
F90
cat > vhinit.c <<'CEOF'
#include "HYPRE_utilities.h"
void vhypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }
CEOF

FFLAGS=(-O2 -ffree-line-length-none -cpp -DNDEBUG -I"$T/utilities" -I"$T/distributed_mesh" -I"$T/solver" -I"$PG/include" -I"$TPL/lib" -I"$TPL/include")
FILES=(
  "$T/utilities/kinds.F90"
  "$T/communication/parallel_info_module.F90"
  "$T/communication/parallel_util_module.F90"
  "$T/distributed_mesh/parallel_communication.F90"
  "$T/utilities/permutations.F90"
  "$T/distributed_mesh/index_partitioning.F90"
  "$T/utilities/integer_set_type.F90"
  "$T/utilities/graph_type.F90"
  "$T/solver/pcsr_matrix_type.F90"
  "$T/solver/hypre_c_binding.F90"
  "$T/solver/fhypre.F90"
  "$T/solver/hypre_hybrid_type.F90"
  "$B/f90_assert.F90"
)
for f in "${FILES[@]}"; do
  [[ -f "$f" ]] || fail "missing source $f"
  mpif90 "${FFLAGS[@]}" -c "$f" >> "$B/compile.log" 2>&1 || { tail -40 "$B/compile.log"; fail "compile failed: $f"; }
done
mpicc -O2 -I"$TPL/include" -c "$T/solver/hypre_ext.c" >> "$B/compile.log" 2>&1 || fail "compile failed: hypre_ext.c"
mpicc -O2 -I"$TPL/include" -c vhinit.c >> "$B/compile.log" 2>&1 || fail "compile failed: vhinit.c"

# ---- Driver program -----------------------------------------------------------
cat > vdriver.F90 <<'F90'
program vdriver
  use kinds
  use parallel_util_module, only: parallel_init
  use pgslib_module
  use parallel_communication
  use index_partitioning
  use pcsr_matrix_type
  use hypre_hybrid_type
  use parameter_list_type
  implicit none
  interface
    subroutine vhypre_init() bind(c, name='vhypre_init')
    end subroutine
  end interface
  character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  real(r8), parameter :: PI = 3.1415926535897931_r8
  real(r8), parameter :: TWOPI = 6.2831853071795862_r8
  integer :: status = 0
  real(r8) :: a
  integer :: nx, ny, nz

  call parallel_init (argv)
  call init_parallel_communication
  call vhypre_init()

  ! name, method, a, rel-tol, abs-tol (<0 = unset), conv-rate-tol, max-ds-iter, max-amg-iter,
  ! logging-level (<0 = unset), expect_ok, max error vs exact solution
  ! -- converging cases: must report stat == 0 and give an accurate solution
  call run_case('CONV_CG_1',     'cg',       1.0_r8,    1.0e-8_r8, -1.0_r8,   0.8_r8, 50, 10,  1, .true., 2.0e-8_r8)
  call run_case('CONV_CG_2',     'cg',       1.0e-4_r8, 1.0e-8_r8, -1.0_r8,   0.6_r8, 50, 10,  1, .true., 2.0e-8_r8)
  call run_case('CONV_GMRES_1',  'gmres',    1.0_r8,    1.0e-6_r8, -1.0_r8,   0.8_r8, 50, 10,  1, .true., 2.0e-6_r8)
  call run_case('CONV_GMRES_2',  'gmres',    1.0e-4_r8, 1.0e-6_r8, -1.0_r8,   0.6_r8, 50, 10,  1, .true., 2.0e-6_r8)
  call run_case('CONV_CG_NOLOG', 'cg',       1.0_r8,    1.0e-8_r8, -1.0_r8,   0.8_r8, 50, 10, -1, .true., 2.0e-8_r8)
  call run_case('CONV_GM_LOG0',  'gmres',    1.0e-4_r8, 1.0e-6_r8, -1.0_r8,   0.6_r8, 50, 10,  0, .true., 2.0e-6_r8)
  call run_case('CONV_BI_NOLOG', 'bicgstab', 1.0_r8,    1.0e-8_r8, -1.0_r8,   0.8_r8, 50, 10, -1, .true., 2.0e-8_r8)
  call run_case('CONV_CG_ATOL',  'cg',       1.0_r8,    1.0e-8_r8, 1.0e-14_r8,0.8_r8, 50, 10, -1, .true., 2.0e-8_r8)
  ! -- iteration-limited cases: must report stat /= 0
  call run_case('MAXIT_CG',      'cg',       1.0e-4_r8, 1.0e-12_r8, -1.0_r8,  0.6_r8,  3,  2, -1, .false., 1.0_r8)
  call run_case('MAXIT_GMRES',   'gmres',    1.0_r8,    1.0e-12_r8, -1.0_r8,  0.9_r8,  4,  1,  0, .false., 1.0_r8)
  ! -- hypre stops on the absolute tolerance before reaching rel-tol: must report stat /= 0
  call run_case('ATOL_CG_LOG1',  'cg',       1.0_r8,    1.0e-10_r8, 1.0e-3_r8, 0.6_r8, 50, 10,  1, .false., 1.0e-1_r8)
  call run_case('ATOL_CG_NOLOG', 'cg',       1.0e-4_r8, 1.0e-10_r8, 1.0e-2_r8, 0.1_r8, 50, 10, -1, .false., 1.0e-1_r8)
  call run_case('ATOL_CG_LOG0',  'cg',       1.0_r8,    1.0e-10_r8, 1.0e-4_r8, 0.95_r8,50, 10,  0, .false., 1.0e-1_r8)
  call run_case('ATOL_GM_NOLOG', 'gmres',    1.0e-4_r8, 1.0e-10_r8, 1.0e-3_r8, 0.6_r8, 50, 10, -1, .false., 1.0e-1_r8)
  call run_case('ATOL_GM_LOG1',  'gmres',    1.0_r8,    1.0e-10_r8, 1.0e-2_r8, 0.1_r8, 50, 10,  1, .false., 1.0e-1_r8)
  call run_case('ATOL_BI_LOG0',  'bicgstab', 1.0_r8,    1.0e-10_r8, 1.0e-3_r8, 0.6_r8, 50, 10,  0, .false., 1.0e-1_r8)
  call run_case('ATOL_BI_NOLOG', 'bicgstab', 1.0e-4_r8, 1.0e-10_r8, 1.0e-4_r8, 0.95_r8,50, 10, -1, .false., 1.0e-1_r8)

  if (is_IOP) then
    if (status == 0) then
      write(*,'(a)') 'VDRIVER_ALL_OK'
    else
      write(*,'(a)') 'VDRIVER_FAILURES'
    end if
  end if
  call pgslib_finalize

contains

  subroutine run_case(name, method, aval, rtol, atol, crt, maxds, maxamg, logl, expect_ok, errtol)
    character(*), intent(in) :: name, method
    real(r8), intent(in) :: aval, rtol, atol, crt, errtol
    integer, intent(in) :: maxds, maxamg, logl
    logical, intent(in) :: expect_ok
    type(pcsr_matrix), target :: matrix
    type(parameter_list), pointer :: params
    type(hypre_hybrid) :: solver
    real(r8), allocatable :: x(:), b(:), u(:)
    integer :: nrow, stat
    real(r8) :: maxerr
    logical :: ok

    a = aval
    nx = 13; ny = 17; nz = 19
    allocate(params)
    call params%set ('krylov-method', method)
    call params%set ('rel-tol', rtol)
    if (atol >= 0.0_r8) call params%set ('abs-tol', atol)
    call params%set ('conv-rate-tol', crt)
    call params%set ('max-ds-iter', maxds)
    call params%set ('max-amg-iter', maxamg)
    if (method == 'cg') call params%set ('cg-use-two-norm', .true.)
    if (method == 'gmres') then
      call params%set ('gmres-krylov-dim', 5)
      call params%set ('amg-smoothing-sweeps', 1)
    end if
    if (logl >= 0) call params%set ('logging-level', logl)
    call params%set ('print-level', 0)

    call create_matrix (matrix)
    call solver%init (matrix, params)
    call solver%setup
    nrow = matrix%graph%row_ip%onP_size()
    allocate(u(nrow), b(nrow), x(nrow))
    call eigenvector (1, 1, 1, u)
    b = eigenvalue(1, 1, 1) * u
    x = 0.0_r8; if (is_IOP) x(1) = 1.0_r8
    stat = -999
    call solver%solve (b, x, stat)
    maxerr = global_maxval(abs(u-x))

    if (expect_ok) then
      ok = (stat == 0) .and. (maxerr <= errtol)
    else
      ok = (stat /= 0) .and. (stat /= -999) .and. (maxerr <= errtol)
    end if
    if (is_IOP) write(*,'(a,1x,a,a,i0,a,es10.3,a,l1)') 'CASE', name, ' stat=', stat, ' maxerr=', maxerr, ' ok=', ok
    if (.not.ok) status = 1
    deallocate(params)
  end subroutine

  subroutine create_matrix (matrix)
    type(pcsr_matrix), intent(out) :: matrix
    integer :: ix, iy, iz, n, j, k, ntot, nloc
    integer, allocatable :: nnbr_g(:,:), nnbr(:,:), offP_index(:)
    type(ip_desc), pointer :: row_ip
    type(pcsr_graph), pointer :: graph
    if (is_IOP) then
      allocate(nnbr_g(6,NX*NY*NZ))
      do iz = 0, NZ-1
        do iy = 0, NY-1
          do ix = 0, NX-1
            n = linear_index(ix,iy,iz)
            nnbr_g(1,n) = linear_index(ix,iy,iz-1)
            nnbr_g(2,n) = linear_index(ix,iy-1,iz)
            nnbr_g(3,n) = linear_index(ix-1,iy,iz)
            nnbr_g(4,n) = linear_index(ix+1,iy,iz)
            nnbr_g(5,n) = linear_index(ix,iy+1,iz)
            nnbr_g(6,n) = linear_index(ix,iy,iz+1)
          end do
        end do
      end do
    else
      allocate(nnbr_g(6,0))
    end if
    ntot = NX*NY*NZ
    nloc = ntot / nPE
    if (this_PE <= modulo(ntot,nPE)) nloc = nloc + 1
    allocate(row_ip)
    call row_ip%init (nloc)
    call localize_index_array (nnbr_g, row_ip, row_ip, nnbr, offP_index)
    call row_ip%add_offP_index (offP_index)
    deallocate(offP_index, nnbr_g)
    allocate(graph)
    call graph%init (row_ip)
    do j = 1, size(nnbr,2)
      call graph%add_edge (j, j)
      call graph%add_edge (j, nnbr(:,j))
    end do
    call graph%add_complete
    call matrix%init (graph, take_graph=.true.)
    do j = 1, size(nnbr,2)
      call matrix%set (j, j, a + 6.0_r8)
      do k = 1, size(nnbr,1)
        call matrix%set (j, nnbr(k,j), -1.0_r8)
      end do
    end do
    deallocate(nnbr)
  end subroutine create_matrix

  integer function linear_index (ix, iy, iz)
    integer, intent(in) :: ix, iy, iz
    linear_index = 1 + modulo(ix,NX) + NX*(modulo(iy,NY) + NY*modulo(iz,NZ))
  end function linear_index

  function eigenvalue (kx, ky, kz) result (lambda)
    integer, intent(in) :: kx, ky, kz
    real(r8) :: lambda
    lambda = a + 4*(sin(PI*kx/NX)**2 + sin(PI*ky/NY)**2 + sin(PI*kz/NZ)**2)
  end function

  subroutine eigenvector (kx, ky, kz, u)
    integer, intent(in) :: kx, ky, kz
    real(r8), intent(out) :: u(:)
    integer :: ix, iy, iz, n
    real(r8) :: dx, dy, dz
    real(r8), allocatable :: u_g(:)
    dx = real(kx,kind=r8) / NX
    dy = real(ky,kind=r8) / NY
    dz = real(kz,kind=r8) / NZ
    if (is_IOP) then
      allocate(u_g(NX*NY*NZ))
      do iz = 0, NZ-1
        do iy = 0, NY-1
          do ix = 0, NX-1
            n = linear_index(ix,iy,iz)
            u_g(n) = cos(TWOPI*(dx*ix + dy*iy + dz*iz))
          end do
        end do
      end do
    else
      allocate(u_g(0))
    end if
    call distribute (u, u_g)
  end subroutine eigenvector

end program vdriver
F90
mpif90 "${FFLAGS[@]}" -c vdriver.F90 >> "$B/compile.log" 2>&1 || { tail -40 "$B/compile.log"; fail "driver compile failed (interface of hypre_hybrid changed?)"; }
mpif90 -o vdriver vdriver.o f90_assert.o kinds.o parallel_info_module.o parallel_util_module.o \
  parallel_communication.o permutations.o index_partitioning.o integer_set_type.o graph_type.o \
  pcsr_matrix_type.o hypre_c_binding.o fhypre.o hypre_hybrid_type.o hypre_ext.o vhinit.o \
  $(find "$PG" -name '*.a' | sort | tr '\n' ' ') $(find "$PG" -name '*.a' | sort | tr '\n' ' ') \
  -L"$TPL/lib" -lpetaca -lHYPRE -Wl,-rpath,"$TPL/lib" >> "$B/compile.log" 2>&1 || { tail -40 "$B/compile.log"; fail "link failed"; }

# ---- Run on 1 and 4 ranks -------------------------------------------------------
overall=0
for np in 1 4; do
  echo "=== $np rank(s) ==="
  out="$B/run_$np.log"
  timeout 300 mpirun -np "$np" ./vdriver > "$out" 2>&1
  rc=$?
  grep -E '^CASE|VDRIVER_|Assertion' "$out" || true
  if [[ $rc -ne 0 ]] || ! grep -q '^VDRIVER_ALL_OK' "$out"; then
    echo "run on $np rank(s) failed (rc=$rc)"
    tail -20 "$out"
    overall=1
  fi
done

[[ $overall -eq 0 ]] || fail "solver behaviour incorrect"
echo PASS
exit 0
