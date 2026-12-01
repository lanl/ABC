# Scale flux by only fluid VOFs when interface tracking is disabled

You are working in a Truchas source tree (3-D multiphysics casting/welding code, modern Fortran). Fix the bug described below.

## Background

The new flow solver uses a volume-tracking driver (`vtrack_driver` module) to advance material volume fractions. It keeps per-cell arrays of "fluid" volume fractions laid out as

1. the `fluids` mobile non-void materials,
2. then the void material (if the problem has one),
3. then one extra component holding the summed volume fraction of all immobile (solid) materials (if the problem has any).

Flux volumes per cell face, however, are stored only for the mobile components (fluids + void); immobile material never moves.

When `FLOW` namelist option `track_interfaces = .false.` is given, the driver skips interface reconstruction and instead uses a simple first-order upwind (donor-cell) advection. That branch currently treats the volume-fraction arrays as if they had only the fluid/void components. In any problem that contains both an immobile material and moving material (e.g. solid + fluid + void), the array expressions are non-conforming, so `track_interfaces = .false.` cannot be used in such problems (bounds-checked builds abort; otherwise results are corrupt).

## Required behaviour (untracked branch, `track_interfaces = .false.`)

For every cell face side `j` (in the cell-ragged face indexing) with outward flux velocity `u_j` (face-normal velocity oriented outward from the cell), face area `A_k`, and time step `dt`:

- The flux volume for each mobile component `m` (each fluid and the void) is
  `flux_vol(m, j) = u_j * A_k * dt * vof_i(m, donor)`,
  where `vof_i` is the start-of-step volume fraction and `donor` is the upwind cell, chosen exactly as the existing code already chooses it (do not change the upwind/donor selection logic or the skipping of off-process faces).
- Only the fluid and void components are scaled; the immobile (solid) component never contributes to flux volumes.
- The end-of-step volume fraction of each mobile component in each on-process cell is its start value plus the sum of that cell's face flux volumes for that component.
- The immobile component of the volume-fraction array must not be altered by the advection, and the volume fractions of immobile materials written back to the material state must remain unchanged.
- This must work for any combination: with/without void, with/without immobile materials, and with any material-number ordering (immobile materials may appear before, between, or after mobile ones).

The interface-tracking branch (`track_interfaces = .true.`) must be unchanged.

## Also required

Enable the option in the regression test deck `test/gap-rad-flow/gap-rad-flow.inp`: in its `&FLOW` namelist, `track_interfaces = .false.` is currently commented out because this path did not work. Make it an active setting (`track_interfaces = .false.`) in that namelist.

## Constraints

- Keep the fix within `vtrack_driver.F90` (plus the deck change). Keep the module's public interface, the layout/shapes of its volume-fraction and flux-volume arrays as described above, and its existing set of `use`d modules/procedures; do not add dependencies on other modules.
- There is no internet access.
- Your solution will be graded by a hidden automated check that you cannot read. It exercises the untracked advection branch numerically (with array-bounds checking enabled) on problems containing fluids, void, and immobile material, and inspects the gap-rad-flow deck.
- Note: the build helper scripts in this environment may not be able to configure this older tree; reason carefully about the code if you cannot build it.
