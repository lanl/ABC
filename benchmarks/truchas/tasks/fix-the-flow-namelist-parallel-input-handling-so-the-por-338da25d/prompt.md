# Fix porous media drag input bug (parallel runs)

Truchas's flow solver has an optional mushy-zone porous-media drag term,
enabled and configured through the `FLOW` namelist:

- `porous_drag` (logical, default `.false.`) — turns the drag term on
- `drag_coef` (real) — the drag coefficient `D_0`
- `drag_implicitness` (real, in [0,1]) — time-discretization implicitness of the drag term

The drag is the Carman–Kozeny form `D(f_l) = D_0 (1 - f_l)^2 / f_l^3`
(`f_l` = liquid volume fraction).

## The bug

The existing regression problem `test/drag/drag-1d.inp` (driven by
`test/drag/test-1d.py`, ctest name `drag-1d`) gives the correct answer when run
on **1** MPI rank: a spatially uniform x-velocity matching the closed form

    u(t) = 1.5 (1 - exp(-2 t))

(e.g. u(1) ≈ 1.296997, u(2) ≈ 1.472527), with zero y/z velocity.

When the very same input deck is run on **2 or more** MPI ranks, the result is
wrong by O(1): the porous drag is effectively not applied (and the
transverse velocity components are no longer zero). Porous-media drag must
behave identically regardless of the number of MPI ranks. Find and fix the
cause in the input handling of the porous drag settings.

## Requirements

- With `porous_drag = T`, a run on N ranks (N = 1, 2, 4, ...) must produce the
  same velocity field as the serial run (to round-off), and for
  `drag-1d.inp` must match `u(t) = 1.5(1 - exp(-2t))` within the existing test
  tolerances (4e-5 at t = 1, 1e-5 at t = 2; transverse components within 1e-12).
  Changing `drag_coef` must be honoured in parallel too (e.g. `drag_coef = 2e6`
  in that deck gives `u(t) = 0.75(1 - exp(-4t))`).
- With `porous_drag = F` (or omitted), drag must be off on all ranks.
- Serial behaviour, the existing `drag-1d` test, and the meaning/defaults of all
  other `FLOW` namelist keywords must be unchanged. Do not change the input
  syntax.

## Build / test

    /opt/truchas-tools/configure-truchas.sh Release
    /opt/truchas-tools/build-truchas.sh
    /opt/truchas-tools/test-truchas.sh -R '^drag-1d$'

MPI (`mpiexec`) is available for multi-rank runs.

## Constraints

- No internet access.
- Your work will be graded by a hidden check you cannot read; it builds the
  tree and runs the drag problem on 1, 2 and 4 ranks with various
  `porous_drag`/`drag_coef` settings, comparing against the closed-form solution
  and the serial result.
