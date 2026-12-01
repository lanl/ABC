# Fix the Kuprat grid-to-grid data mapper for mixed-cell-type meshes

Truchas includes Andrew Kuprat's grid-to-grid data mapper (`src/truchas/data_mapping/kuprat/`, module `grid_mapping_module`). It computes the intersection volumes between the cells of two meshes covering the same region. It then maps cell fields from one mesh to the other (`compute_int_volumes`, `map_cell_field`, `grid_vols`, `grid_vol_fracs`, ...). Truchas uses it, for example, to map data between the heat-transfer mesh and the electromagnetics tet mesh (`kuprat_mapper_type`).

The mapper accepts either a pure tet mesh (`node_elt` dimensioned `(4,nelt)`) or a "hex" mesh (`node_elt` dimensioned `(8,nelt)`). In a hex mesh, tets, pyramids and wedges/prisms are stored as **degenerate hexes**, meaning 8-node hexes with repeated node numbers. `kuprat_mapper_type` uses these conventions, where `cnode` is the cell's native node list:

| cell | 8-node hex connectivity |
|---|---|
| tet (4 nodes) | `cnode([1,1,2,3,4,4,4,4])` |
| pyramid (5 nodes) | `cnode([1,2,3,4,5,5,5,5])` |
| prism (6 nodes) | `cnode([1,4,5,2,3,6,6,3])` |
| hex (8 nodes) | `cnode` |

Each node in a degenerate hex can be the "first" node in any position allowed by these conventions. In general, two neighbouring cells number the corners of a shared face differently. One cell can also see a face as a quadrilateral or a triangle with a repeated node, while its neighbour reaches the same face through a different repeated node.

## The bug

This is a long-standing bug, and it has prevented using mixed-cell-type meshes in any workflow that maps field data between meshes. For degenerate hex cells, the mapper sometimes produces bogus face-neighbour information. Shared interior faces are not recognised, or are not paired correctly, and this causes failures later on. The mapper walks the mesh using the cell-face adjacency structure, and it treats unmatched faces as mesh boundary. So, when the source or target is a hex-type mesh containing degenerate hexes (for example, an all-tet mesh written as degenerate hexes, or a mixed hex/tet/pyramid/prism mesh), you get one or more of these:

- warnings that `GET_VOLS_AROUND_ELTA` failed for some elements,
- cells whose intersection volumes are wrong or missing (volume fractions far from 1 where the two meshes cover exactly the same domain),
- mapped fields that do not preserve constants, are not conservative, or take the default value in cells that are fully covered.

Fix the mapper so that it builds correct cell-face adjacency for hex-type meshes containing any mix of genuine and degenerate hexes. Use these rules:

- Two faces of different cells are neighbours exactly when they have the same set of **distinct** node numbers, regardless of node ordering, the starting node, or which node is repeated.
- A face with fewer than three distinct nodes is a **degenerate face** (a collapsed edge or point). It must still be flagged as degenerate (the module's `DEGENERATE_FACE` marker) and is never matched to a neighbour.
- A face with three or four distinct nodes and no matching face on another cell is a boundary face (the `BOUNDARY` marker).
- Neighbour links must be symmetric. If face `k` of cell `j` matches face `kk` of cell `jj`, record both directions (adjacent cell and adjacent face index).
- Pure tet meshes (`(4,nelt)`) and non-degenerate hex meshes must keep working as they do now.

You may assume the input mesh topology is valid (each interior face is shared by exactly two cells).

## Constraints

- Do not change the public interface of `grid_mapping_module`. Keep the public procedure names, their argument lists and optional arguments, and the public types `gm_mesh` and `grid_int_vols`. `gm_mesh` keeps its components `nnod`, `nelt`, `pos_node(3,nnod)`, `node_elt(4|8,nelt)` and `block_elt(nelt)`.
- The Kuprat package must still compile on its own as plain Fortran with `gfortran-11` (`-cpp`). Its sources may `use` other Truchas modules only if those modules are themselves pure Fortran with no MPI or third-party library dependencies (general-purpose utility modules elsewhere in `src/truchas/` are fine). Do not add dependencies on MPI, HDF5, logging services, parallel communication, or similar.
- The full Truchas CMake configure of this snapshot may fail in this container (it can fail to detect the bundled HDF5). You can test the mapper by compiling the files in `src/truchas/data_mapping/kuprat/`, plus any pure-Fortran modules they use, directly with `gfortran-11 -cpp` and linking a small driver program of your own. The `Test/` subdirectory has example drivers, but they rely on Exodus/ASCII mesh readers.
- There is no internet access.

## How the result is graded

A hidden check that you cannot read will grade your work. It compiles the Kuprat mapper package from your tree with `gfortran-11` and links it with a test driver that uses only the public interface above. The driver builds several pairs of meshes that exactly cover the same unit cube, all with a single element block:

- structured hex meshes,
- pure tet meshes (`(4,nelt)`),
- all-tet meshes stored as degenerate hexes, and
- mixed meshes of hexes, pyramids, prisms and tets.

The degenerate cells follow the conventions in the table above, with randomised node numbering and randomised choice of starting node, consistent with those conventions. The driver calls `compute_int_volumes` for each pair (degenerate-hex meshes appear as the source mesh A), then checks:

- the cell volumes reported by `grid_vols` match the exact geometric volumes (relative error ≤ 1e-8),
- `grid_vol_fracs` (non-strict) gives volume fractions within 1e-6 of 1 for every cell of both meshes,
- with `preserve_constants`, a constant field maps to the same constant to within 1e-6, in both forward and `reverse_order` directions,
- with `exactly_conservative`, the integral of a nonuniform field is conserved (relative error ≤ 1e-8), and the default mapping conserves it to within 1e-6 and stays within the source field's bounds,
- the driver runs to completion without aborting.
