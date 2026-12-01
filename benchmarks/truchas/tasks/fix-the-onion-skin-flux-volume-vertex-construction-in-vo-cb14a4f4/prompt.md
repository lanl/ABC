# Fix onion-skin flux volume calculation on non-hex meshes

Truchas's VOF volume tracker (under `src/truchas/physics/volume_tracking/`) has a bug. When it advects volume fractions on meshes that contain tetrahedral, wedge (triangular prism) or pyramid cells, material gets left behind. The regression decks `test/advection/advection-3b.inp` (mesh `mesh4.gen`: mixed tet/pyramid/wedge/hex) and `test/advection/advection-3c.inp` (mesh `mesh5.gen`: all tets) show it. Both advect a planar two-fluid interface at uniform, constant velocity normal to the interface, and the volume fractions should be advected exactly. Instead, cells the interface has already passed keep some of the downstream fluid, and the volume of the upstream fluid is not conserved. On all-hex meshes (e.g. advection-1a) everything works.

## Background

For two-material ("onion skin") donor cells, the tracker:

1. reconstructs a planar interface in the cell;
2. for each outflow face, builds a polyhedral *flux volume*. This volume rests on the face and extends back into the donor cell along the cell edges that leave that face. Its far end is adjusted iteratively until its volume equals the requested face flux `dt * u_n * face_area`;
3. truncates that flux volume by the interface plane to get the volume of each material that is fluxed.

The bug is in step 2, the construction of the flux-volume vertices and the evaluation of their volume. On a face with **three** vertices (every tet face, the two triangular faces of a wedge, the four triangular faces of a pyramid), the vertex mapping and the volume formula used in the iteration don't describe the same polyhedron. They also don't match the vertex layout that the truncation step (step 3) expects. So the volume that gets truncated is not the requested flux volume, and the wrong amount of each material is moved. Quadrilateral faces (hex faces, the wedge's side faces, the pyramid's base) are handled correctly. Their behaviour must not change.

## What you must do

Fix the onion-skin flux-volume construction so that, for every supported cell type (tet, pyramid, wedge, hex) and every face of those cells:

- the flux-volume vertices describe a valid polyhedron that rests on the fluxing face and extends into the donor cell;
- the volume used to converge the flux-volume iteration is the volume of that same polyhedron;
- the polyhedron passed to the interface truncation step is that same polyhedron, in a vertex layout the truncation code handles correctly. Note that triangular faces can be handled as degenerate quadrilaterals, which is how the truncation code already treats triangular cell faces.

You are free to choose how to implement the fix.

### Constraints

- Keep the public interface of the `volume_tracker` type (`volume_tracker_type` module) unchanged: the `init(mesh, nrealfluid, nfluid, nmat, liq_matid, params)` and `flux_volumes(vel, vof_n, vof, flux_vol, fluids, void, dt)` type-bound procedures, with the same argument meanings.
- Keep the fix inside the volume-tracking sources (`src/truchas/physics/volume_tracking/`). From there you may use the existing `kinds`, `cell_topology` and `cell_geometry` modules. Do not make the volume tracker depend on new Truchas modules outside these.
- Don't change hex-mesh results, and don't change the results for cells that flux only through quadrilateral faces.

## Required behaviour (what will be checked)

A hidden check, which you cannot read, will grade your work. It compiles the volume-tracking modules from your tree and drives `volume_tracker%flux_volumes` directly with two fluids, no void and no solid, using the default tracker parameters (`cutoff = 1e-8`, nested dissection on) and 1–4 subcycles. The test setup is:

- **Meshes:**
  - structured meshes of unit cubes, each subdivided into 6 tets, or 2 wedges (prism axis along either z or x), or 6 pyramids (apex at the cube centre), or left as hexes;
  - the existing `test/advection/mesh4.gen` and `test/advection/mesh5.gen` meshes.
- **Flow:** uniform velocity of magnitude 1 along ±x or ±y, giving a face-normal flux on every face. The step size keeps the per-step flux well below half of any cell's volume.
- **Initial condition:** a planar interface normal to the velocity. Fluid 1 is upstream, fluid 2 is downstream, and cut cells start with their exact geometric volume fractions.

After many steps (total advected distance about 2 length units), the check requires all of the following:

1. **No material left behind and none sent ahead:** every cell lying entirely more than 1.5 length units upstream of the exact interface position has a fluid-1 volume fraction of 1 within an absolute 1e-9. Every cell lying entirely more than 1.5 units downstream has a fluid-1 fraction of 0 within 1e-9.
2. **Correct transport:** the total fluid-1 volume equals its initial volume plus the exactly swept volume (cross-section × distance), within 1e-8 relative to the domain volume.
3. The tracker must not stop with a fatal error, such as a flux-volume iteration that fails to converge or a flux renormalisation failure. Hex, z-prism wedge and pyramid cases must keep behaving as they do now (they already satisfy 1–2).

The check does not compare cut-cell values near the interface against a reference, does not look at log or diagnostic text, and does not depend on how you structure the fix internally.

## Environment notes

- No internet access is available.
- The full Truchas application does not build in this container at this point in the repository's history: `/opt/truchas-tools/configure-truchas.sh` expects a `config/linux-gcc.cmake` that this tree doesn't have, and the TPL stack is newer than this tree supports. So the regression decks can't be run end to end. You can still compile individual Fortran sources with `gfortran-11 -cpp -ffree-line-length-none -I src/truchas/utilities ...` to check that your changes compile, and you can reason about or unit-test the geometry directly.
