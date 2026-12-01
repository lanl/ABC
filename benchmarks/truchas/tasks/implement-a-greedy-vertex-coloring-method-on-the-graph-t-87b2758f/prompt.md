# Add a patch-coloring algorithm for radiation-enclosure visualization (vizre)

The RadE tool `vizre` writes a radiation enclosure (and its patch data, if any) to a GMV
file. At the moment, when the enclosure has patches, it gives each patch a **random**
number (face variable `patch_rand`) so you can tell patches apart visually. Random values
are not deterministic and neighbouring patches can end up looking alike. Replace this with
a proper **patch coloring**: adjacent patches must get different colors.

## Required work

### 1. Vertex coloring on `TYPE(GRAPH)` (module `graph_type`, `src/truchas/utilities/graph_type.F90`)

Add a public type-bound procedure, called as

```fortran
call g%vertex_coloring(vcolor, ncolor)
```

- `vcolor`: `integer, allocatable, intent(out) :: vcolor(:)`
- `ncolor`: `integer, intent(out)`

Behaviour:

- `vcolor` is allocated with size `N` (the number of graph nodes); `vcolor(j)` is the color
  of vertex `j`.
- Colors are integers in `[1, ncolor]`; `ncolor` is the number of colors used, i.e. every
  color value `1..ncolor` is used by at least one vertex (so `ncolor == maxval(vcolor)`).
- Adjacent vertices always have different colors.
- `ncolor <= D + 1`, where `D` is the maximum vertex degree (number of distinct neighbours,
  self edges not counted). Consequently a graph without edges uses exactly one color.
- Use a **greedy** algorithm: visit the vertices one at a time (ordering them by degree,
  largest first, is recommended, à la Welsh–Powell) and give each the smallest color not
  already used by one of its colored neighbours. The exact color assigned to each vertex is
  up to you; only the properties above are checked.
- Vertex coloring is undefined for graphs initialized with `SELF_EDGE=.true.`. Such graphs
  are silently ignored: the procedure returns with `vcolor` **not allocated** (no error,
  no abort).
- The graph may be disconnected, may have been built through any mix of `add_edge`
  (scalar or array form) and `add_clique`, and may have had edges added more than once.
- Document the new procedure in the module's interface header comment, like the others.

### 2. Patch coloring on `TYPE(RE_PATCH)` (module `re_patch_type`, `src/tools/RadE/patching/re_patch_type.F90`)

Add a public type-bound **function**, called as

```fortran
pcolor = this%patch_coloring(e)
```

where `this` is the `TYPE(RE_PATCH)` object and `e` is the `TYPE(ENCL)` enclosure (from
`re_encl_type`) that the patch data describes. The result is
`integer, allocatable :: pcolor(:)`.

- If `this%has_patches` is true, `pcolor` has length `this%npatch`, and `pcolor(p)` is the
  color of patch `p`, an integer in `[1, D+1]` where `D` is the maximum number of
  distinct neighbouring patches any patch has.
- Two patches are **adjacent** when a face of one shares an edge with a face of the other
  (use the enclosure's face edge-neighbour structure, i.e. the existing face-neighbour
  utilities for the enclosure surface, combined with the face-to-patch map
  `this%f2p_map`). Faces in the same patch do not make a patch adjacent to itself.
  Mesh-boundary edges with no neighbour face add no adjacency. Adjacent patches must get
  different colors. Patch IDs need not be spatially ordered, and the enclosure surface
  may consist of several disconnected pieces.
- If `this%has_patches` is false (each face is its own patch), the result is left
  unallocated.
- The function must depend only on `this%npatch`, `this%has_patches`, `this%f2p_map` and the
  enclosure surface connectivity (`e%nface`, `e%xface`, `e%fnode`; `e%nnode`/`e%x` exist
  as well). It must not need any other `ENCL` component (group info, source info,
  symmetry data, ...) to be allocated, must not do any file I/O, and must not need MPI to
  be initialized. It is a serial procedure.
- Use the vertex coloring from part 1 to do the coloring.

### 3. `vizre` (`src/tools/RadE/vizre.F90`)

When the enclosure has patches, write the deterministic patch coloring (expanded to faces
with the existing `patch_to_face_array`) as a GMV face variable, in place of the
random-number variable. Name the variable `pcolor`.

## Constraints

- Keep the existing public interfaces and public components of `TYPE(GRAPH)`,
  `TYPE(RE_PATCH)` (`npatch`, `f2p_map`, `has_patches`, ...) and `TYPE(ENCL)` unchanged;
  the hidden check builds these objects directly and sets those components itself.
- Put the new code in the modules named above. You may use other existing modules that are
  already available to them (e.g. `integer_set_type`, `sort_utilities`, `f08_intrinsics`,
  `patching_tools`), but do not make them depend on new modules outside
  `src/truchas/utilities/` or `src/tools/RadE/patching/`.
- The code must compile with gfortran 11 (`-cpp`, `-fimplicit-none`); it is built in
  release mode (`-DNDEBUG`, so `ASSERT` is a no-op).
- **No internet access** is available.
- The result will be graded by a **hidden check you cannot read**. The check compiles the
  modules above and runs property tests of `vertex_coloring` (many different graphs,
  including the self-edge case) and of `patch_coloring` (small hand-built quad-surface
  enclosures with various patch layouts). It checks the properties listed above, not
  any particular color assignment.

Note: the project's CMake configure may not work in this container for this snapshot.
You can compile the relevant modules directly, e.g. with `gfortran-11` or with `mpif90`
using `OMPI_FC=gfortran-11` (netCDF headers/libraries are under `/opt/truchas-tpl`).
