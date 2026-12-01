# Check if the hypre hybrid solver converges

Truchas wraps HYPRE's ParCSR "hybrid" linear solver (diagonally-scaled Krylov
iterations, switching to BoomerAMG-preconditioned Krylov iterations when the
convergence rate is poor) in the Fortran type `hypre_hybrid`
(`src/truchas/solver/hypre_hybrid_type.F90`). It is configured through a
`parameter_list` (keys such as `krylov-method`, `rel-tol`, `abs-tol`,
`max-ds-iter`, `max-amg-iter`, `logging-level`, `print-level`, ...), and used as

```fortran
call solver%init(A, params)
call solver%setup
call solver%solve(b, x, stat)          ! stat == 0 means "converged"
call solver%get_metrics(num_itr, num_dscg_itr, num_pcg_itr, rel_res_norm)
```

## The bug

`solve` currently decides `stat` purely from the error code returned by
HYPRE's hybrid solve (nonzero only when HYPRE returns `HYPRE_ERROR_CONV`).
HYPRE does not reliably flag non-convergence that way: a solve can stop
without reaching the requested relative tolerance (for example because an
absolute tolerance `abs-tol` was satisfied first, or because an iteration
limit was hit) and HYPRE still returns success, so the wrapper reports
`stat = 0` for a solve that did not meet `rel-tol`.

## Required behaviour

Make `hypre_hybrid%solve` genuinely check convergence:

1. After the HYPRE solve, obtain HYPRE's **final relative residual norm**
   (‖r‖₂/‖b‖₂ as reported by the hybrid solver) and compare it to the
   `rel-tol` value given in the parameter list at `setup` time.
   - If the final relative residual norm is **greater than** `rel-tol`,
     `solve` must return a **nonzero** `stat`, no matter why HYPRE stopped
     (iteration limits, `abs-tol` satisfied, HYPRE's own error code, ...).
   - If it is less than or equal to `rel-tol` and HYPRE reported no error,
     `stat` must be `0` (existing converging behaviour is unchanged).
   - HYPRE does not expose the final absolute residual norm, so only the
     relative criterion is required.
   - The (possibly unconverged) solution must still be copied back into `x`
     as before.
2. HYPRE only computes/records the final relative residual norm when the
   hybrid solver's logging level is at least 1. The wrapper must therefore
   make sure logging is at least 1 **even when `logging-level` is omitted from
   the parameter list or set to 0** (larger requested levels are still
   honoured). Consequently, after any `solve`, `get_metrics(rel_res_norm=...)`
   must return the true final relative residual norm (a positive number for a
   nonzero residual), regardless of the requested `logging-level`.

Keep the public interface of `hypre_hybrid` (`init`, `setup`, `solve`,
`matrix`, `get_metrics` and their argument lists) unchanged, and do not make
`hypre_hybrid_type.F90` depend on any additional Truchas modules beyond the
ones it already uses (`kinds`, `fhypre`, `pcsr_matrix_type`,
`index_partitioning`, `parameter_list_type`). Changes to the HYPRE Fortran
bindings (`fhypre.F90`, `hypre_c_binding.F90`) are allowed if you need them.

## Environment notes

- No internet access is available.
- The result is graded by a hidden check that you cannot read. It builds the
  solver module from your tree and runs serial solves of a 3-D 7-point
  Laplacian-type system with `cg`, `gmres`, and `bicgstab`, with and without
  `logging-level`, checking `stat` and the `rel_res_norm` reported by
  `get_metrics`.
- The installed HYPRE is version 2.31 (`/opt/truchas-tpl`). The full CMake
  build of this older tree is not supported by the container tooling, but the
  solver sources can be compiled directly, e.g. with
  `OMPI_FC=gfortran-11 OMPI_CC=gcc-11 mpifort -cpp -ffree-line-length-none
  -I src/truchas/utilities -I /opt/truchas-tpl/lib ...` and linked with
  `-L/opt/truchas-tpl/lib -lpetaca -lyajl -lHYPRE -llapack -lblas`
  (note that HYPRE 2.31 requires `HYPRE_Initialize()` to be called after
  `MPI_Init` in a standalone program).
