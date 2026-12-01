# Add a cell volume method to the Truchas Python package

The Truchas Python post-processing package (`src/python/truchas/`) provides a
`TruchasData` class for reading Truchas HDF5 output. It already exposes the
mesh through `node_coordinates()`, `cell_node_map()` and a `centroids()` method
that returns per-cell centroids. Add a **`volumes()` method to `TruchasData`**
that returns the volume of every cell in the mesh.

## Background: mesh storage

Truchas writes the mesh with an 8-column cell-node connectivity
("degenerate hex" form). Each row of `cell_node_map()` (0-based node indices,
already reordered by `TruchasData` into its cell/node ordering) describes one
cell, and the true cell type is encoded by repeated nodes (0-based column
indices `cn[0..7]`):

| Cell type | Test (checked in this order) | Distinct nodes, in order |
|---|---|---|
| tetrahedron | `cn[0] == cn[1]` | `cn[1:5]` (4 nodes) |
| pyramid     | `cn[4] == cn[5]` | `cn[0:5]` (4 base quad nodes, then apex) |
| wedge/prism | `cn[4] == cn[7]` | `cn[0:6]` (bottom triangle `cn[0:3]`, top triangle `cn[3:6]`) |
| hexahedron  | otherwise        | all 8 (bottom quad `cn[0:4]`, top quad `cn[4:8]`) |

These are the same tests `centroids()` already uses.

## Requirements

1. `TruchasData.volumes()` takes no arguments and returns a 1-D NumPy float
   array of length `ncell`, where entry `i` is the volume of cell `i` in the
   same cell ordering used by `cell_node_map()` and `centroids()`.
2. Each cell's volume must be computed for its true element type (after
   collapsing the degenerate-hex connectivity as above), and must agree — to
   round-off (relative error well below 1e-9) — with the cell volume Truchas
   itself computes in the Fortran module
   `src/truchas/distributed_mesh/cell_geometry.F90` (`tet_volume`,
   `pyramid_volume`, `wedge_volume`, `hex_volume`). In particular:
   - tet: the signed triple-product volume `((x2-x1) · ((x3-x1) × (x4-x1)))/6`;
   - hex: the exact volume of the cell defined by the trilinear map of its
     8 vertices (Ushakova's formula — half the sum of 10 signed tet volumes:
     the 8 corner tets plus the 2 internal tets, i.e. the average of two
     different 4-corner-tets-plus-1-internal-tet subdivisions), which
     is exact also for cells with non-planar (warped) faces;
   - pyramid and wedge: the corresponding formulas treating them as degenerate
     hexahedra, as in `cell_geometry.F90`.
   Note that on warped (non-planar-faced) cells, naive decompositions into a
   few tetrahedra give *different* answers; the result must match the formulas
   above. Positively oriented cells (as Truchas writes them) must give positive
   volumes.
3. Repeated calls must return the same values (caching the result on the
   object, as `centroids()` does, is appropriate).
4. `centroids()` must continue to return the vertex average of each cell's
   distinct nodes, unchanged in behaviour. Sharing the element-type detection
   between `centroids()` and `volumes()` is encouraged.
5. Nothing else in the class's behaviour should change.

## Notes

- You have no internet access.
- Your work will be graded by a hidden check you cannot read. It loads
  `TruchasData` from `src/python/truchas/TruchasData.py` and calls
  `volumes()` (and `centroids()`) on Truchas HDF5 output files, including
  golden outputs already in `test/` (all-hex, all-tet, hex+wedge and mixed
  tet/pyramid/wedge/hex meshes) and synthetic files containing warped cells of
  every type with non-trivial CELLMAP/NODEMAP orderings, comparing per-cell
  volumes against the formulas above.
- Only `numpy` and `h5py` should be needed; the Truchas Fortran build is not
  required to exercise this class.
