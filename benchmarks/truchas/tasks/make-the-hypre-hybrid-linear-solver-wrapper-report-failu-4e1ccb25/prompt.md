# Check if hypre hybrid solver converges

Truchas wraps hypre's ParCSR *hybrid* solver (diagonally-scaled Krylov first,
switching to BoomerAMG-preconditioned Krylov if convergence is too slow) in the
`hypre_hybrid` derived type, module `hypre_hybrid_type`
(`src/truchas/solver/hypre_hybrid_type.F90`). Its `solve(b, x, stat)` method is
supposed to return `stat == 0` only when the linear system was actually solved to
the requested tolerance, and `stat /= 0` otherwise.

## The bug

Currently `solve` decides success purely from the error code returned by
hypre's hybrid solve call. hypre does not reliably report a convergence failure
through that error code, so `solve` can return `stat = 0` even though the final
relative residual is far above the `rel-tol` the caller asked for. A concrete
example: when an `abs-tol` is supplied, hypre stops as soon as the absolute
residual criterion is met and returns no error, even if the relative residual
`||r||_2/||b||_2` is still orders of magnitude larger than `rel-tol`; `solve`
then reports success.

## Required behaviour

Make `hypre_hybrid%solve` verify convergence itself:

1. After the hypre solve, obtain the **final relative residual norm** of the
   solve from hypre (the same quantity `get_metrics` returns as
   `rel_res_norm`, i.e. hypre's final relative residual norm for the hybrid
   solver) and compare it with the `rel-tol` value that was given in the
   parameter list at `setup` time.
2. If that final relative residual norm is **greater than `rel-tol`**, `solve`
   must return `stat /= 0` (any nonzero value). This applies regardless of
   whether `abs-tol` was given and regardless of which Krylov method (`cg`,
   `gmres`, `bicgstab`) is used. Only the relative residual is compared (hypre
   does not expose a final absolute residual norm for this solver).
3. The existing failure path (hypre returning `HYPRE_ERROR_CONV`, e.g. the
   iteration limits being hit) must still yield `stat /= 0`.
4. Solves that do reach `rel-tol` must still return `stat == 0` with the same
   accurate solution as before.
5. hypre only records the final relative residual norm when its logging is
   enabled (logging level ≥ 1). The check must work correctly **whatever the
   user supplies for the optional `logging-level` parameter — including when it
   is omitted (default) or set to 0.** With logging off, hypre reports a
   residual norm of 0, which must not be mistaken for convergence.
6. The solution vector `x` must still be returned from hypre in all cases
   (converged or not).

## Constraints

- Do not change the public interface of `hypre_hybrid` (`init`, `setup`,
  `solve`, `matrix`, `get_metrics` and their argument lists), nor the meaning of
  the existing parameter-list keys (`rel-tol`, `abs-tol`, `conv-rate-tol`,
  `max-ds-iter`, `max-amg-iter`, `krylov-method`, `gmres-krylov-dim`,
  `cg-use-two-norm`, `logging-level`, `print-level`, `amg-*`).
- Keep `hypre_hybrid_type.F90` depending only on the modules it already uses
  (`kinds`, `fhypre`, `pcsr_matrix_type`, `index_partitioning`,
  `parameter_list_type`). If you need additional hypre entry points, add them to
  `fhypre.F90` / `hypre_c_binding.F90`.
- The source must remain valid for gfortran 11.

## Environment notes

- There is **no internet access**.
- The full CMake configure of this tree does not succeed in this container, so
  you cannot rely on the normal Truchas build. The solver modules can be
  compiled directly with the MPI wrapper (`OMPI_FC=gfortran-11 mpif90`,
  `OMPI_CC=gcc-11 mpicc`) against hypre 2.31 installed under `/opt/truchas-tpl`
  (`include/`, `lib/libHYPRE.so`; the petaca `parameter_list_type` module and
  `libpetaca.so` are in `/opt/truchas-tpl/lib`). PGSLib is vendored in
  `src/packages/pgslib`. The existing unit test
  `src/truchas/solver/Test/test_hypre_hybrid_type.F90` shows how the type is used.
- Your work will be graded by a **hidden check you cannot read**. It compiles
  the solver modules from your tree and runs a driver on 1 and 4 MPI ranks that
  solves a periodic 3-D 7-point Laplacian-type system (as in the existing unit
  test) with a variety of settings: converging cases (must give `stat == 0` and
  an accurate solution), iteration-limited cases, and cases where `abs-tol`
  causes hypre to stop early with a relative residual above `rel-tol` (both
  must give `stat /= 0`), with `logging-level` set to 1, set to 0, or omitted.
