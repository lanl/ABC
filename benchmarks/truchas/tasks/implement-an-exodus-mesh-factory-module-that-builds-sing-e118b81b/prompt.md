# Add methods for generating simple Exodus meshes

Truchas represents unstructured meshes in memory with the `EXODUS_MESH` derived type, defined in `src/truchas/exodus/exodus_mesh_type.F90`. Its components are `num_dim`, `num_node`, `num_elem`, `num_eblk`, `num_nset`, `num_sset`, `coord(:,:)`, `eblk(:)`, `nset(:)` and `sset(:)`; see that file for the details. Right now the only way to get one of these objects is to read an Exodus file. For testing and for simple problems we want to be able to generate meshes of rectangle and brick domains directly in code.

Add a new Fortran module **`exodus_mesh_factory`** in a new file **`src/truchas/exodus/exodus_mesh_factory.F90`**, and register that file in `src/truchas/exodus/TruchasFiles.cmake` so it is compiled into the Truchas library alongside the other `exodus/` sources.

## Public interface

The module must make public a generic subroutine **`create_rect_exodus_mesh`** with the four specific forms below. The dummy argument names are part of the interface, because callers may pass the optional arguments by keyword. `r8` means `real64` from `iso_fortran_env`, and integers are default integers. The `mesh` argument is `type(exodus_mesh)` or `class(exodus_mesh)`, `intent(out)`. The module may also re-export `exodus_mesh`, but it does not have to.

1. **3D, explicit grids:** `call create_rect_exodus_mesh(mesh, x, y, z [, eps])`
   `real(r8), intent(in) :: x(:), y(:), z(:)`; `real(r8), intent(in), optional :: eps`
   This creates a hexahedral (HEX8) mesh. Its nodes are the tensor product of the strictly increasing 1-D grids `x`, `y` and `z`, whose first and last values give the extent of the domain.

2. **2D, explicit grids:** `call create_rect_exodus_mesh(mesh, x, y [, eps])`
   This is the same as form 1, but it creates a quadrilateral (QUAD) mesh in 2D.

3. **Corner/interval form:** `call create_rect_exodus_mesh(mesh, xmin, xmax, ncell [, ratio] [, eps])`
   `real(r8), intent(in) :: xmin(:), xmax(:)`; `integer, intent(in) :: ncell(:)`; `real(r8), intent(in), optional :: ratio(:), eps`
   - `xmin` and `xmax` are the opposite extreme corners of the domain.
   - All the arrays have size 2 (giving a QUAD mesh) or size 3 (giving a HEX8 mesh).
   - `ncell(d)` is the number of intervals along axis `d`.
   - The intervals are equal by default. If `ratio` is present, the interval lengths along axis `d` form a geometric sequence where each interval is `ratio(d)` times the length of the one before it. The first node and the last node must lie exactly at `xmin(d)` and `xmax(d)`.

4. **Parameter-list form:** `call create_rect_exodus_mesh(mesh, params, stat, errmsg)`
   `type(parameter_list), intent(inout) :: params` (from petaca's `parameter_list_type`); `integer, intent(out) :: stat`; `character(:), allocatable, intent(out) :: errmsg`

   On success, `stat == 0`. On any error, `stat /= 0` and `errmsg` must be allocated and hold a non-empty explanatory message. The parameter list has this layout:
   ```
   {
     "dimen":        integer, 2 or 3 (default 3)
     "x-axis":       axis sublist (required)
     "y-axis":       axis sublist (required)
     "z-axis":       axis sublist (required only if dimen == 3)
     "noise-factor": real (default 0; valid range 0 <= value <= 0.3)
   }
   ```
   Each axis sublist has this layout:
   ```
   {
     "coarse-grid": real vector, at least 2 values, strictly increasing (size n+1)
     "intervals":   integer vector, size n, each value >= 1
     "ratio":       real vector, size n, each value > 0 (optional; default all 1.0)
   }
   ```
   The values are `real(r8)` and default-integer parameters.

   Segment `j` of the coarse grid, from `coarse-grid(j)` to `coarse-grid(j+1)`, is divided into `intervals(j)` subintervals. Within that segment the subinterval lengths form a geometric sequence with successive ratio `ratio(j)`. The endpoints of every coarse-grid segment must appear exactly as nodes.

   The resulting 1-D grids for the axes are combined exactly as in forms 1 and 2. The value of `noise-factor` acts as `eps`; with the default of 0 there is no perturbation.

   Each of the following must produce `stat /= 0`, and none of them may abort the program:
   - `dimen` is not 2 or 3, or is not an integer.
   - `noise-factor` is negative, is greater than 0.3, or is not a real.
   - A required axis sublist is missing, or the axis key is present but is not a sublist.
   - `coarse-grid` or `intervals` is missing or has the wrong type.
   - `coarse-grid` has fewer than 2 values or is not strictly increasing.
   - `intervals` is the wrong length (it must be `size(coarse-grid)-1`) or has a value less than 1.
   - `ratio` is present but is the wrong length or has a value that is not positive.

### Geometric grading formula

Divide `[a, b]` into `n` intervals with ratio `r`. The lengths are `h, r*h, r^2*h, ..., r^(n-1)*h`, where `h = (b-a) / (1 + r + ... + r^(n-1))`. A value of `r = 1` gives a uniform grid.

## Required mesh contents (all forms)

- **Counts:** `num_dim` is 2 or 3. If the axis grids have `nx`, `ny` (and `nz`) intervals, then `num_node = (nx+1)(ny+1)[(nz+1)]` and `num_elem = nx*ny[*nz]`.
- **Coordinates:** `coord` has shape `(num_dim, num_node)`, and each node of the tensor-product grid appears exactly once. Without perturbation, the coordinates must match the grid values to within about 1e-10 of the domain length.
- **Element blocks:** there is exactly one element block (`num_eblk = 1`), with `id = 1` and `num_elem = num_elem`. In 2D it has `elem_type = 'QUAD'` and `num_nodes_per_elem = 4`; in 3D it has `elem_type = 'HEX8'` and `num_nodes_per_elem = 8`. `connect` has shape `(num_nodes_per_elem, num_elem)`, and each grid cell appears exactly once as an element.
- **Local node ordering (standard Exodus):** for a cell spanning index ranges `[i-1,i] x [j-1,j] (x [k-1,k])`, local node 1 is the corner with the smallest x, y (and z).
  - QUAD nodes 1..4 go counter-clockwise: `(i-1,j-1), (i,j-1), (i,j), (i-1,j)`.
  - HEX8 nodes 1..4 are those same four corners at `k-1`, and nodes 5..8 are the same four corners at `k`.
- **Node sets:** there are none (`num_nset = 0`).
- **Side sets:** there is one side set for each side of the domain, so 4 in 2D and 6 in 3D. Their IDs are:
  - `1` for x = xmin and `2` for x = xmax
  - `3` for y = ymin and `4` for y = ymax
  - `5` for z = zmin and `6` for z = zmax (3D only)

  Each side set lists every boundary element face on its side exactly once. `num_side` must equal that count, and `elem` and `face` must have that size. `face` holds the Exodus local side number.
  - QUAD side `s` joins local nodes `s` and `s mod 4 + 1`. This gives ymin → 1, xmax → 2, ymax → 3, xmin → 4.
  - HEX8 sides, using the convention already tabulated in `exodus_mesh_type.F90`, are 1:{1,2,6,5}, 2:{2,3,7,6}, 3:{3,4,8,7}, 4:{1,5,8,4}, 5:{1,4,3,2}, 6:{5,6,7,8}. This gives ymin → 1, xmax → 2, ymax → 3, xmin → 4, zmin → 5, zmax → 6.
- **Validity:** the mesh's `defined()` method must return true.
- **Free choices:** the order in which nodes, elements, side sets and sides are numbered is up to you. However, the node and element numbering must not depend on `eps`: two calls with the same grids, one with `eps` and one without, must produce identical `connect` arrays and corresponding node indices.

## Random perturbation (`eps` / `noise-factor`)

If `eps` is absent or zero, the coordinates are exactly the tensor grid. If `eps > 0`, each node is randomly displaced. For each component, the size of the displacement is at most `eps` times the node's local cell size. The local cell size is the minimum, over all coordinate directions, of the lengths of the grid intervals adjacent to the node.

Boundary nodes must **not** move in the direction normal to any domain side they lie on. Their coordinate in that direction stays exactly on the bounding plane, so the domain is preserved. With `eps > 0`, at least some interior coordinates must actually change. Connectivity and side sets are unaffected by the perturbation.

## Dependencies

The new module is a low-level utility and is checked by compiling it standalone. Besides Fortran intrinsic modules, it may use only:
- `exodus_mesh_type`
- petaca's `parameter_list_type`
- `string_utilities` and `kinds` from `src/truchas/utilities`
- the `ASSERT`/`INSIST` macros from `f90_assert.fpp` (via `#include "f90_assert.fpp"`)

Do not change `exodus_mesh_type.F90`, `string_utilities.F90` or `kinds.F90` in ways that would break their existing interfaces.

## Constraints

- You have **no internet access**.
- The full Truchas CMake configuration may not work in this environment. You can compile and test the module standalone with `gfortran-11 -cpp`. Use `-I src/truchas/utilities` to pick up `f90_assert.fpp`. The prebuilt petaca module and library are in `/opt/truchas-tpl/lib`: link with `-L/opt/truchas-tpl/lib -lpetaca`. You will also need to provide your own `f90_assert(file, line)` subroutine when linking a test program.
- Your work will be graded by a **hidden automated check** that you cannot read. It builds your module and exercises all four interface forms, the mesh contents, the side sets, grading, perturbation and parameter-list error handling described above.
