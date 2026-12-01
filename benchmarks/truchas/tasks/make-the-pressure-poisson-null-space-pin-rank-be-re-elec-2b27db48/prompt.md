# Truchas: pick the pressure-pin rank again every time step

## Background

The new flow solver in Truchas (`src/truchas/flow/`) solves a pressure-Poisson equation in its projection step. If the problem has **no pressure Dirichlet boundary anywhere and no void**, every pressure boundary is Neumann. The Poisson operator then has a null space: pressure is only defined up to a constant. The solver removes that null space by "pinning" pressure on one boundary face. On exactly **one MPI rank**, it finds a pressure-Neumann boundary face whose face type is regular fluid, and adds a homogeneous (zero-value) Dirichlet-type contribution, `coeff = (ds·n)/rho_f/volume`, to that face's cell diagonal. If the chosen rank finds no such face, the run stops with `TLS_fatal("Cannot pin pressure.  Please fix algorithm.")`.

## The bug

Right now the rank that does the pinning is picked **once**, during flow boundary-condition initialization. It is the lowest-numbered rank that owns any pressure-Neumann boundary faces. That choice never changes after that.

In a solidification problem, the cells on that rank can all freeze partway through the run, so the rank has no regular fluid left. Fluid still exists on other ranks, so the flow solve still runs. But the fixed pin rank can no longer find a regular-fluid Neumann face, and the run aborts with "Cannot pin pressure". In parallel runs, the other ranks are left blocked in collective calls, so the job hangs until it is killed.

You can reproduce this with the existing regression deck `test/freezing-flow/freezing-flow-1.inp` (mesh `mesh1.g` in the same directory) on 2, 3 or 4 MPI ranks. This is a 3 × 0.6 × 0.6 column that freezes from its x = −1.5 end; all walls are `slip`. The serial run completes.

## What to do

Change the solver so that the pinning rank is **chosen again at every pressure-projection setup (every time step)**, from the current state, instead of once at initialization:

- A rank is eligible to pin only if, in the current time step, it **both** owns at least one pressure-Neumann boundary face **and** has at least one on-process cell of regular (non-void, non-solid) fluid. Compute that per-rank "any real fluid on this process" flag from the cell types of the rank's on-process cells only. Do this alongside the existing global `any_real_fluid` flag in the flow properties.
- Out of the eligible ranks, exactly one rank (for example the lowest-numbered eligible rank) adds the pin. Every rank must agree on which rank that is, so the election has to be collective and consistent across ranks.
- Keep everything else the same: pinning still happens only when there is no pressure Dirichlet boundary and no void; the pin itself is the same; serial runs and problems with pressure Dirichlet boundaries must behave as before.

The commit message for the original fix was: *"Select PE to apply pressure neumann fix each time step"*.

## How the result will be judged

A hidden check grades your work. You cannot read it. It builds your tree and runs Truchas decks with `mpirun`, then inspects the HDF5 output (`<deck>_output/<deck>.h5`). It requires all of the following:

1. **`test/freezing-flow/freezing-flow-1.inp`, unchanged, on 1, 2, 3 and 4 MPI ranks.** Each run must finish normally ("truchas terminated normally") without the "Cannot pin pressure" abort and without hanging. Each run must write the three dumps at t = 0, 0.2 and 2.5. At t = 0.2 and t = 2.5:
   - `max |Z_P| ≤ 1e-10` and `max |Z_VC| ≤ 1e-10` (the fluid must stay at rest, with zero pressure);
   - `Z_TEMP` must match the stored golden data in `test/freezing-flow/freezing-flow-1_golden/freezing-flow-1.h5` within 5e-6 at t = 0.2 and 2e-5 at t = 2.5;
   - the solid volume fraction (`VOF` column 0) must match the golden data within 5e-6 at t = 0.2 and 1e-8 at t = 2.5.

   Cells are matched by centroid, so the cell ordering that comes from the partitioning does not matter.
2. **A buoyant variant of the same deck on 1, 2, 3 and 4 ranks.** It is `freezing-flow-1.inp` with these changes:
   - `body_force_density = 0.0, -10.0, 0.0` in `&PHYSICS`;
   - a `'density deviation'` property on the liquid phase, a polynomial function `-0.05*(T-7)`;
   - output every 0.05 up to t = 1.0, with `phase_start_times = 0.2`.

   The liquid convects while it freezes, and on more than one rank the initially chosen pin rank freezes solid around t ≈ 0.44. Each run must reach t = 1.0 without aborting or hanging, with finite fields and bounded velocity. For every dump up to and including t = 0.2, it must also agree with the serial result of the reference solution:
   - cell velocities within 1e-4;
   - pressure in fully-liquid cells within 5e-3, compared after subtracting each field's mean over those cells, so the pressure constant does not matter.

Results only need to be correct to these tolerances. Which eligible rank you choose, and how you write the code, are up to you.

## Building and running

- This 2018-era tree does **not** configure or build unmodified with the container's toolchain and third-party libraries. A helper kit is installed at `/opt/truchas-compat`:
  - `/opt/truchas-compat/build.sh [SOURCE_TREE]` copies the tree (by default the Truchas checkout you are working in) to `/tmp/truchas-compat/src`. It applies build-compatibility patches to that copy only, then configures (Release) and builds it. Use `COMPAT_ROOT=<dir>` to choose a different scratch location. A full build takes about 20 s.
  - `/opt/truchas-compat/run.sh NPROCS deck.inp`, run from the deck's directory, runs the most recently built executable with `mpirun`.
  - The hidden check builds your tree the same way, so you do not need to edit build files. Edit only the Truchas sources.
- The Python/ctest regression drivers in `test/` are Python 2 and are not usable here. Run decks directly and inspect the `.h5` output with Python 3 (`h5py` and `numpy` are available).
- Runs that hit the bug in parallel hang after the fatal message. Always wrap `mpirun` in `timeout` (a normal run of these decks takes a few seconds).
- There is **no internet access**.
