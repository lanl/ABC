# Fix wedge (prism) cell volumes and add a volume-weighted cell centroid

Truchas is being extended to run on hybrid (mixed-element) meshes containing
tetrahedra, pyramids, wedges (triangular prisms) and hexahedra. Running a simple
steady linear heat-conduction problem on such a mesh exposed a bug: **wedge cells
get the wrong volume.** For example, the unit right prism with vertices

```
1:(0,0,0)  2:(1,0,0)  3:(0,1,0)  4:(0,0,1)  5:(1,0,1)  6:(0,1,1)
```

has volume 1/2, but the code reports 1/6.

The cell-geometry routines live in the Fortran module `cell_geometry`
(`src/truchas/distributed_mesh/cell_geometry.F90`). Its public function
`cell_volume(x)` takes a `real(r8)` array `x(3,n)` of vertex coordinates and selects
the cell type from the number of vertices `n`: 4 = tet, 5 = pyramid, 6 = wedge,
8 = hex. Vertex ordering follows the ExodusII conventions already used by the
code's cell topology:

- tet: vertices 1–4;
- pyramid: base quad 1-2-3-4, apex 5;
- wedge: bottom triangle 1-2-3, top triangle 4-5-6, with vertex 4 joined to 1,
  5 to 2 and 6 to 3 by the lateral edges;
- hex: bottom quad 1-2-3-4, top quad 5-6-7-8, with 5 above 1, 6 above 2, and so on.

A well-oriented cell (for example the unit cell above, or a hex with bottom face
1-2-3-4 counter-clockwise when viewed from the top face) must have positive volume.

## Required changes

1. **Fix the wedge volume.** `cell_volume` must return the correct volume for
   any well-oriented wedge, including general skewed or distorted ones. A wedge's
   quadrilateral faces may be non-planar. Interpret each such face as the
   bilinear (ruled) surface through its four vertices, so the required volume is
   the exact volume of the trilinear-isoparametric linear wedge. This is the same
   convention the existing pyramid and hex volumes already satisfy. It is also
   what you get by averaging the volumes from the two ways of splitting each quad
   face along a diagonal, which is why the existing code averages a symmetric set
   of tetrahedra. Volumes for tets, pyramids and hexes must stay correct.

2. **Add a public function `cell_center` to module `cell_geometry`.** It takes
   the same argument as `cell_volume` (`real(r8), intent(in) :: x(:,:)`, shape
   `(3,n)` with n = 4, 5, 6 or 8 using the ordering above) and returns a
   `real(r8)` 3-vector: the **volume-weighted centroid** (centre of mass, assuming
   uniform density) of the cell. Do not return the plain vertex average. Form it
   from a tetrahedral decomposition of the cell: the centroid is
   Σ Vₜ·cₜ / Σ Vₜ, where Vₜ is a sub-tet's volume and cₜ its centroid (the
   average of its 4 vertices). For a cell whose faces are all planar, the result
   must equal the exact centroid of the polyhedron. Make it `pure` so it matches
   the rest of the module. For any other vertex count, the result is up to you.

3. **Fix the Python helper `TruchasMesh.centroids()`** in
   `src/python/Truchas/output.py.in`. Truchas output stores every cell as an
   8-entry connectivity row of degenerate hexes, laid out as follows:

   - tet: `[n1,n1,n2,n3,n4,n4,n4,n4]`;
   - pyramid: `[n1,n2,n3,n4,n5,n5,n5,n5]`;
   - wedge: `[n1,n2,n3,n4,n5,n6,n6,n5]`;
   - hex: `[n1..n8]`.

   `centroids()` must return, for every cell, the arithmetic mean of the
   coordinates of that cell's **distinct** nodes (4, 5, 6 or 8 of them). Today the
   wedge case is wrong. Keep the method's existing interface and its
   cell-type detection.

## Notes

- Numerical results are checked to a relative tolerance of about 1e-10, over many
  randomly mapped and distorted cells of every type.
- Do not change the existing public interface of `cell_geometry`; only add
  `cell_center`.
- There is no internet access. A hidden check that you cannot read grades your
  solution. It compiles `cell_geometry.F90` on its own (with only the `kinds`
  module and `f90_assert.fpp` from `src/truchas/utilities`), calls `cell_volume` and
  `cell_center` directly, and runs `TruchasMesh.centroids()` on synthetic
  connectivity. So the module must keep compiling without any new dependencies.
