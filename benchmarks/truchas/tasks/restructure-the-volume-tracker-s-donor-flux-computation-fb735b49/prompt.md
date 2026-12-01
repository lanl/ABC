# Restrict nested-dissection reconstruction to cells with more than two materials

## Background

Truchas's unsplit volume tracker (`src/truchas/physics/volume_tracking/`, type
`volume_tracker`) computes material donor flux volumes for every cell face in
each advection subcycle. To do this it reconstructs the material interfaces in
each donor cell using one of two methods:

- **Onion-skin** reconstruction (a PLIC plane per interface, located with
  `locate_plane_os`, with flux volumes computed by truncating the face flux volumes).
- **Nested-dissection** reconstruction (the cell polyhedron is split material by
  material in priority order with `multimat_cell%partition`, and flux volumes come
  from `multimat_cell%outward_volflux`).

The `nested_dissection` parameter (logical, default `.true.`) picks the method
right now, and it applies to the **whole mesh**. If it is true, every cell goes through
nested dissection, including pure cells and two-material cells. Nested dissection only
buys anything in cells with three or more materials. In cells with two or fewer it costs
more, and it can be less robust. For example, it can abort with
`"in nested dissection outward_volflux: negative fluxes calculated!"` in two-material
cells where onion skin works fine.

## Required change

Make the choice per cell instead of mesh-wide. When computing donor fluxes for
cell `i`:

- Use **nested-dissection** reconstruction for the cell **only if**
  `nested_dissection` is enabled **and** the cell has **more than two
  materials**. A material is present in cell `i` when its volume fraction there is
  **strictly greater than the tracker's volume-fraction cutoff** (the `cutoff`
  parameter, default `1.0e-8`). The test is `count(vof(:,i) > cutoff) > 2`. Do not
  use `> 0`, since that gives different results.
- In **every other cell**, use the existing **onion-skin** reconstruction. That covers
  pure and two-material cells when `nested_dissection` is true, and all cells when it is
  false.

Both per-cell computations must produce exactly the flux volumes the existing code
gives for that cell today: the same reconstruction, the same flux-volume calculation,
the same arguments (normals, cutoff, priority, iteration limit, and so on). Only the
selection logic changes. Restructuring the code is welcome, and the original author did
it this way: split the two whole-mesh donor-flux loops into per-cell routines, called
from a single loop that dispatches on each cell. Keep the `'reconstruct/advect'` timer
around the whole donor-flux cell loop.

Do **not** change anything else in the volume tracker:

- interface-normal computation, including the onion-skin normal accumulation in
  `normals`
- flux renormalization, acceptor fluxes, volume accumulation, and boundedness
  enforcement
- input parameters and their defaults

Keep the public interface of `volume_tracker` (`init`, `flux_volumes`, `normals`)
and the signatures of `init` and `flux_volumes` unchanged. Do not add new module
dependencies (`use` statements) to `volume_tracker_type.F90` beyond the modules
the volume-tracking code already uses. Making the internal helper procedures
private is fine.

## Expected observable behaviour

- In a problem where no cell ever holds more than two materials above the cutoff,
  the volume fractions and accumulated flux volumes from `flux_volumes` must be
  **identical** (to round-off, ≤ 1e-12) whether `nested_dissection` is true or
  false. They must also match the current onion-skin results.
- In a problem with cells holding three materials, results with
  `nested_dissection = .true.` must still use nested dissection in those cells.
  They must match a per-cell implementation that does exactly the above, and they
  must differ from an onion-skin-only run.
- Results with `nested_dissection = .false.` must be unchanged from today.

## Notes

- There is no internet access.
- Your work is graded by a hidden check you cannot read. It compiles the
  volume-tracking sources from your tree, drives `volume_tracker%init` /
  `flux_volumes` on small hexahedral-mesh advection problems (two-material and
  three-material, with `nested_dissection` on and off), and compares the
  resulting volume fractions and flux volumes against the behaviour described
  above.
