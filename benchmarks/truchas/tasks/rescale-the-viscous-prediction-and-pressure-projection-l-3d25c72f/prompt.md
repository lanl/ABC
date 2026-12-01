# Make the flow viscous and pressure solvers symmetric, and enable CG

You are working in a checkout of **Truchas**, LANL's 3-D multiphysics code for casting and welding (modern Fortran, CMake). The source tree is your current workspace.

## Background

The new incompressible flow solver lives in `src/truchas/flow/`. Input decks select it with the `FLOW` namelist; the legacy solver uses `LEGACY_FLOW` and is out of scope. Each time step does two linear solves through the Hypre hybrid (DS/AMG-preconditioned Krylov) solver, wrapped by `hypre_hybrid_type`:

* the **viscous velocity prediction**, one scalar system per velocity component, configured by the `FLOW_VISCOUS_SOLVER` namelist;
* the **pressure projection**, a Poisson-type system, configured by `FLOW_PRESSURE_SOLVER`.

Both are finite-volume discretizations on unstructured meshes. Right now each cell's equation is assembled in "per unit volume" form: every coefficient and right-hand-side contribution of row *j* is divided by the volume of cell *j*. The face-coupling coefficients are naturally symmetric (the coefficient that face *f* adds to row *i*, column *k* equals the one it adds to row *k*, column *i*). Dividing each row by its own cell volume breaks that symmetry whenever neighbouring cells have different volumes. So on general meshes both matrices are non-symmetric, conjugate gradients (`krylov_method = 'cg'`) is not valid, and decks have had to use GMRES. For example, `test/ds8/ds8.inp` notes that CG "DOES NOT WORK -- MATRIX NOT SYMMETRIC".

## What to do

Reformulate the assembly of **both** systems so that the matrices handed to Hypre are symmetric on arbitrary unstructured meshes (non-uniform hexes, tets, mixed). Each cell's equation should be multiplied through by its cell volume instead of having its coefficients divided by it. The discrete solution must not change: you are rescaling equations, not altering the discretization. Do this consistently for every contribution to these systems and to the velocity update. Missing a single term changes the physics. The contributions are:

* inertial/mass terms and the old-time momentum on the right-hand side;
* viscous face fluxes, both implicit (matrix) and explicit (RHS), including velocity Dirichlet / no-slip boundary faces and zero-normal-velocity (slip) faces;
* the pressure-gradient term in the predictor RHS;
* advective momentum fluxes: interior donor-cell upwinding, inflow and outflow boundaries;
* solidification terms (`solidified_rho`), implicit and explicit parts;
* the tangential surface-tension (Marangoni) boundary condition, `condition = 'surface tension'`;
* the path used when no prediction matrix is solved (e.g. inviscid flow), where velocity is obtained by dividing by the diagonal coefficient;
* the projection matrix, its RHS (the divergence of the predicted face velocities), and its pressure-Dirichlet boundary contributions.

After your change, flow problems must run correctly with `krylov_method = 'cg'` for both `FLOW_VISCOUS_SOLVER` and `FLOW_PRESSURE_SOLVER`, and give the same answers as before (as GMRES gave on the original code).

Constraints:

* Keep solving these systems through the existing Hypre hybrid solver path. Do not replace the linear solver or bypass it, and do not change input namelists, keywords, or output file contents.
* Do not change the discretization, the boundary-condition semantics, time stepping, or anything else that would alter computed fields.
* Do not hard-code solver choices. The user's `krylov_method` must be honoured.
* Converting existing test decks from GMRES to CG is welcome but not required and not graded.

## How it will be graded

A hidden check you cannot read grades the result. It builds your tree and runs several short flow problems on 4 MPI ranks. Every problem uses `krylov_method = 'cg'` with tight tolerances for both flow solvers. The problems are:

* buoyancy-driven natural convection (viscous flow plus heat transfer) on a tetrahedral mesh;
* inviscid flow through a diverging duct, with velocity inflow and pressure outflow, on a non-uniform hex mesh;
* free-surface fluid/void flow on a non-uniform mesh;
* viscous flow with freezing (solidification) and an inflow/outflow channel;
* a tangential surface-tension (Marangoni) driven Couette flow;
* viscous pipe flow driven by pressure Dirichlet BCs with a no-slip wall.

Some meshes are scaled with `coordinate_scale_factor`, so cell volumes are not 1.

The check passes only if all of the following hold for every problem:

1. **Symmetry.** Every matrix the flow solver passes to the Hypre hybrid solver is symmetric to round-off. This covers all three predictor components and the projection, at every step. Symmetry is measured on the assembled global matrix as ‖A − Aᵀ‖_F / ‖A‖_F ≤ 1e-10.
2. **Unchanged physics.** The run completes and writes the same output times. At each output time, the cell-centred velocity `Z_VC`, the pressure `Z_P` (compared after subtracting its mean, since it is determined only up to a constant), the temperature `Z_TEMP` and the volume fractions `VOF` agree with reference results from a correct implementation. The tolerance is roughly 1e-6 relative to the field's maximum magnitude (1e-5 to 1e-4 for temperature and VOF), plus a tiny absolute floor. The reference is identical, to well within these tolerances, to what the original code produces with GMRES. A correct rescaling therefore reproduces it. Any missed or doubled volume factor in a term exercised by these problems changes the fields by orders of magnitude more than the tolerance.

The algebraic turbulence model (`TURBULENCE` namelist) is not exercised by the check.

## Building and running

* **No internet access.** Do not try to download anything.
* This tree predates the container's toolchain (gfortran 11, HDF5 1.14, recent petaca/hypre), so the stock `/opt/truchas-tools/configure-truchas.sh` cannot configure it directly. The environment provides `/tmp/truchas-compat/bin/build-compat.sh [SOURCE_TREE]`. It copies the tree to `/tmp/truchas-compat/src`, applies toolchain-compatibility shims to the copy only (your sources are never modified), and builds the executable `/tmp/truchas-compat/build/src/truchas/t-linux.x86_64.gnu.opt-3.1.0-alpha` in about 20 s. Re-run it after each edit. The hidden check builds your tree with the same shims, so do not rely on edits to the compatibility layer.
* Run a deck with: `cd <dir with deck and mesh> && mpirun --oversubscribe -np 4 <binary> deck.inp`. The output goes to `deck_output/deck.h5`.
* The in-tree Python regression drivers are Python 2 and will not run here. `python3` with `numpy` and `h5py` is available for inspecting output. Fields are under `Simulations/MAIN/Series Data/Series N/` (`Z_VC`, `Z_P`, ...). Cells are in partition order, so map them with `Simulations/MAIN/Non-series Data/CELLMAP` before comparing runs.
* Useful decks to experiment with: `test/nat-conv/nat-conv-tet.inp`, `test/diverging-duct/diverging-duct-1a.inp`, `test/free-surf-flow/free-surf-flow-5.inp`, `test/freezing-flow/`, `test/tangential-surface-tension/`, `test/pipe-flow/`, `test/ds8/ds8.inp`. One good self-check: run a deck on the original code with GMRES, then on your code with CG, and compare the fields. Watch the log for "projection solve unsuccessful" or "prediction solve unsuccessful".
