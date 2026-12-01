# Fix simple volume tracker sign errors and neglected volume normalization

Truchas has two volume trackers for multi-material flow. The geometric tracker
reconstructs interfaces. The **simple volume tracker** (module
`simple_volume_tracker_type`, type `simple_volume_tracker`) does no reconstruction
and is meant to be a plain first-order donor-cell (upwind) scheme. It is selected
whenever the `&FLOW` namelist sets `track_interfaces = .false.`.

Its `flux_volumes` procedure is broken. It has sign errors in how it picks the
upwind donor and applies the flux update, and it never normalizes the fluxed
volumes by the cell volume. With it enabled, a two-fluid advection problem
either does not move the interface at all, or produces volume fractions far
outside [0,1] that do not conserve material. Fix `flux_volumes` so the simple
tracker is a correct donor-cell scheme.

## Required behaviour

`flux_volumes(this, vel, vof_n, vof, flux_vol, fluids, void, dt)` must behave as
follows. It implements the deferred binding of `volume_tracker_class`; keep that
interface unchanged.

- `vel(j)` is indexed like the mesh's cell-face list `cface`, i.e. by (cell, local
  face) pairs. It is the face-normal velocity on that face, oriented **outward
  from the cell that owns entry `j`**. A positive value means outflow from that
  cell.
- `vof_n(:, i)` holds the old volume fractions of cell `i`. Its rows are the
  `fluids` real fluids, then the void (if `void == 1`), then any solid.
- **Flux volumes.** For every on-process cell `i` and each of its faces (entry
  `j`, mesh face `k`), set `flux_vol(:, j)` (first `fluids+void` rows) to the
  signed volume of each fluid that leaves cell `i` through that face during `dt`:
  `vel(j) * area(k) * dt * (donor volume fractions)`. Positive means outflow and
  negative means inflow. The donor is the true upwind cell:
  - outflow (`vel(j) > 0`): the donor is cell `i` itself;
  - inflow: the donor is the cell on the other side of the face, i.e. the face
    neighbour of `i`. This neighbour may be an off-process (ghost) cell, and it
    must be the correct physical neighbour whatever the face's orientation in the
    mesh;
  - a boundary face with no neighbour cell: the donor is cell `i` itself. Inflow
    through such a face carries in the cell's own current fractions.
- **Volume-fraction update.** For every on-process cell, copy all rows of
  `vof_n` into `vof`. Then, for the fluid and void rows, apply

  `vof(m, i) = vof_n(m, i) - (sum over the faces j of cell i of flux_vol(m, j)) / volume(i)`

  so that net outflow lowers the fraction. The fluxes are volumes, so they must
  be divided by the cell volume to become fractions.
- The off-process (ghost) part of `vof` must still be updated through the
  existing parallel ghost exchange. Results must not depend on the number of MPI
  ranks.

In practice: for a uniform velocity on a uniform hexahedral mesh, one step must
reproduce the classic 1-D first-order upwind update
`v_i ← v_i − C (v_i − v_{i−1})`, where `C = |u| dt / h` and `h` is the cell
length. At the inflow boundary, the "upstream" value is the boundary cell's own
value. Volume fractions must stay in [0,1], sum to 1 in each cell, and total
material must be conserved apart from the flux across the domain boundary.

## How it will be graded

A hidden check that you cannot read builds your tree and runs several short
`prescribed_flow` two-fluid advection problems with `track_interfaces = .false.`
in serial and in parallel. They use the hexahedral meshes in `test/advection`,
some rotated and some scaled to non-unit cell sizes, with velocity directed both
along and against the axis of the channel. The check compares the final cell
volume fractions against an independent first-order donor-cell calculation to
within 1e-8. It also checks boundedness and that the fractions sum to one.

Notes:
- Only the Fortran source needs to change. This is an old snapshot. The stock
  helper scripts (`/opt/truchas-tools/configure-truchas.sh`, etc.) may not
  configure or build it unmodified against this container's compilers and
  libraries. The hidden check applies its own toolchain-compatibility handling,
  so you do not need to fix the build system.
- There is no internet access.
