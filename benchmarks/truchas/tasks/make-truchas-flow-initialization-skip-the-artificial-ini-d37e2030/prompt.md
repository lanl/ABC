# Truchas: initialize pressure to zero when there is no fluid

## Background

Truchas's incompressible-flow solver sets up its initial state at startup, before the first time step. If the user does not supply the initial pressure field (a normal start, not a restart), the solver works it out from the pressure boundary conditions and the initial velocity field. It does this by running its predictor/projection machinery as an artificial time step, then keeping the resulting cell-centred pressure and the cell-centred dynamic-pressure gradient (the gradient divided by density).

That initial-pressure computation is ill-posed when the initial state contains **no real fluid**, meaning no cell holds any non-void, non-immobile fluid. One example is a problem with flow enabled where the whole domain starts as an immobile solid that melts later. In that case the projection has no fluid cells to work with and no cell where the pressure null space can be pinned. The run currently aborts during initialization, with an assertion failure inside the flow boundary-condition / pressure-pinning code, before any output is written.

Note that the regular flow time step already handles the "no real fluid right now" case: it skips the solve and sets the velocities to zero. Only the startup path is missing this handling.

## What you must do

Fix flow initialization so that a simulation whose initial state has no real fluid starts and runs.

When flow is initialized from a normal (non-restart) start and there is **no real (non-void) fluid anywhere in the domain** (judged across all MPI ranks, using the same notion of "real fluid" the flow solver already uses each time step):

- do **not** run the artificial initial-pressure solve;
- set the cell-centred pressure field to exactly **0** in every cell;
- set the cell-centred dynamic-pressure gradient (the gradient-of-pressure-over-density state carried into the first time step) to exactly **0** in every cell.

The initial velocity handling should otherwise stay as it is. With no fluid present, the velocities are zero.

When the initial state **does** contain real fluid, behaviour must stay exactly as it is now: the initial pressure is still computed by the existing procedure.

## Observable requirements (what will be checked)

These are checked by running the built `truchas` executable on small input decks and reading the `.h5` output (`Z_P` is the cell pressure, `Z_VC` the cell velocity, `Face_Vel` the face velocity):

1. A deck with `flow = .true.` and `heat_transport = .true.`, whose only initial `BODY` fills the whole domain with an `immobile = .true.` material, must run to its final time without aborting. This must hold with and without a gravitational `body_force_density`, in serial and on several MPI ranks.
   - In every output series, including t = 0, `Z_P` must be identically zero (|p| ≤ 1e-12 everywhere, finite), and `Z_VC` and `Face_Vel` must be zero (≤ 1e-12).
2. A deck of the same kind where heating at a boundary melts the immobile solid into a mobile liquid phase partway through the run must:
   - write `Z_P` identically zero at t = 0;
   - keep running normally after liquid appears, through to the final time, with finite pressure;
   - keep the fluid at rest under gravity (velocities at round-off level).
3. Existing with-fluid behaviour must not change. For example, the single-fluid hydrostatic problem `test/hydrostatic/hydrostatic-1a.inp` must still produce the correct linear hydrostatic pressure `p = const − 2y` (to ~1e-9 after removing the mean) and zero velocity.

## Building and running in this environment

This source tree is from 2019. The image's stock commands (`/opt/truchas-tools/configure-truchas.sh`, `build-truchas.sh`, `test-truchas.sh`) **cannot build it unmodified**: the image's compiler, HYPRE and petaca are newer, and `config/linux-gcc.cmake` and `scipy` are missing.

A helper is provided for building and running locally:

```
/opt/truchas-tools/truchas-compat-build.sh /workspace /tmp/tc   # builds a shimmed COPY of the tree
source /tmp/tc/env.sh                                           # sets LD_LIBRARY_PATH and $TRUCHAS_EXE
cd <dir with deck + mesh> && mpirun -np 1 $TRUCHAS_EXE deck.inp
```

The helper applies small toolchain-compatibility edits to its private copy only. Your tree is never modified. (If the helper is not at that path, look in `/usr/local/bin`.) The grader builds your tree the same way. **Do not make toolchain or build-system changes to your tree.** Confine your change to the flow-solver source. The tree's `ctest` Python drivers depend on scipy, which is not installed, so test by running decks directly. `test/freezing-flow/` has a suitable mesh (`mesh1.g`) and a flow + heat-transport deck you can adapt.

## Constraints

- There is no internet access.
- A hidden check that you cannot read will grade your work. It builds your tree and runs decks like the ones above.
