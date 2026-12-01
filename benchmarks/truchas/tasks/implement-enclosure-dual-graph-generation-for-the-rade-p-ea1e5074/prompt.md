# Enclosure dual-graph generation for the RadE patching tools

Truchas's radiation-enclosure tools (`src/tools/RadE`, with patching work in `src/tools/RadE/patching`) need a way to build the **dual graph** of an enclosure surface mesh. Each enclosure face is a node of the dual graph. Two faces are joined by a dual edge when they share a mesh edge. Implement this as described below. The work adds new code: three new Fortran modules in `src/tools/RadE/patching/`, added to the `libre` source list in `src/tools/RadE/CMakeLists.txt`, plus one new public procedure in the existing `cell_topology` module (`src/truchas/distributed_mesh/cell_topology.F90`).

## Enclosure description and conventions

A mixed-element enclosure surface is given by the integer arrays `xface(:)` and `fnode(:)`. `fnode(xface(j):xface(j+1)-1)` are the nodes of face `j`, and `nface = size(xface) - 1`. Faces can be triangles, quads, or general polygons. Node numbers are positive. The nodes of a face run counter-clockwise about its normal, so face `j` with nodes `n1..nm` has `m` **oriented edges**. Local edge `k` runs from node `k` to node `k+1`, and the last one wraps around from node `m` to node `1`. Two faces are consistently oriented neighbors across an edge when each contains the edge in the **opposite** direction from the other.

## Required interfaces

All integers are default `integer` (32-bit). Reals are `real(r8)` from the existing `kinds` module, i.e. `real64`.

### 1. `cell_topology` — new public `get_edge_nodes`

```fortran
pure subroutine get_edge_nodes (fnodes, index, enodes, normalize, reverse)
  integer, intent(in) :: fnodes(:), index
  integer, allocatable, intent(out) :: enodes(:)
  logical, intent(in), optional :: normalize, reverse
```
This returns the two nodes of oriented edge `index` of the face `fnodes`: `[fnodes(index), fnodes(index+1)]`, or `[fnodes(m), fnodes(1)]` when `index == m = size(fnodes)`. If `reverse` is present and true, the two nodes are swapped. `normalize` is accepted but has no effect, because an edge's orientation is fixed by its node order.

### 2. Module `edge_hash_type` — derived type `edge_hash`

This is a hash function for edges. Following the commit author, base it on an integer hash from the Hash Function Prospector project (github.com/skeeto/hash-prospector), for example the two-round xorshift-multiply-xorshift 32-bit hash. Hash each key component, combine the results with a commutative operation such as XOR, and hash again to reduce the bias of the combination.
- `call h%init(hsize)` takes `integer(int32), intent(inout) :: hsize`, the minimum desired hash size (> 0). It must redefine `hsize` to a power of two `P` with `hsize_in <= P <= 2*hsize_in`.
- `call h%hash(key, h1)` takes `integer(int32), intent(in) :: key(2)` (non-negative node numbers) and `integer(int32), intent(out) :: h1`. The result `h1` must lie in `[0, P-1]` and must not change when the two key components are swapped. Values should be reasonably well spread over the range: for `hsize = 1000` (so `P = 1024`), hashing about `4*P` distinct node pairs must hit at least `P/4` distinct addresses.

### 3. Module `edge_neighbor_table_type` — types `edge_neighbor_table` and `edge_neighbor`

This is a short-lived lookup structure, built on `edge_hash`, that maps an edge to the faces containing it.
- `type edge_neighbor` has three public integer components, `j`, `k` and `p`.
- `call table%init(xface, fnode)` builds the table.
- `call table%get_neighbors(edge, nhbrs)` takes `integer, intent(in) :: edge(:)`, an ordered pair of nodes, and `type(edge_neighbor), allocatable, intent(out) :: nhbrs(:)`. It returns one entry for every face edge that matches `edge` in either direction. The returned array has size 0 if there are none, and the entries can be in any order. In each entry:
  - `%j` is the face number.
  - `%k` is the **global sequential side index** of that edge within the whole enclosure: the edges of face 1 are numbered `1..m1`, then those of face 2, and so on. This index equals `xface(j) + (local edge index) - 1`.
  - `%p` is `+1` if the face contains the edge in the same direction as the query `edge`, and `-1` if it contains it in the opposite direction.

### 4. Module `patching_tools`

```fortran
subroutine get_face_neighbor_array (xface, fnode, xfnhbr, fnhbr, stat, normals, max_angle)
  integer, intent(in) :: xface(:), fnode(:)
  integer, allocatable, intent(out) :: xfnhbr(:), fnhbr(:)
  integer, intent(out) :: stat
  real(r8), intent(in), optional :: normals(:,:), max_angle   ! max_angle in radians
```
This returns the dual graph as a CSR adjacency, where `fnhbr(xfnhbr(j):xfnhbr(j+1)-1)` are the faces adjacent to face `j`.
- `xfnhbr` has size `nface+1`, with `xfnhbr(1) = 1`. Face `j` has one slot per edge, so `xfnhbr(j+1) - xfnhbr(j)` equals the number of nodes of face `j`.
- Slot `xfnhbr(j)+k-1` corresponds to local edge `k` of face `j`, using the convention above.
- Each edge's slot holds one of:
  - **The neighbor face number** if exactly one *other* face contains that edge, and it does so in the opposite direction.
  - **0** if no other face contains the edge (a boundary edge).
  - **A negative tag** for bad topology. This applies when the edge (in either direction) is contained in more than one other face, or when the single other face contains it in the **same** direction (inconsistent orientation). Every slot of every face involved in that bad edge gets the same negative tag, and different bad edges get different negative tags. In that case `stat` must be nonzero. `stat` is 0 when no bad edges exist.
- Large-angle culling: when both `normals` and `max_angle` are present, `normals(:,j)` is the unit normal of face `j` (shape `3 x nface`). A valid neighbor pair `(j, jj)` is **not** linked when `acos(dot_product(normals(:,j), normals(:,jj))) >= max_angle`. In that case both slots are left as 0, and the dot product should be clamped to at most 1 before taking `acos`. Culling never hides bad-topology tags. When the optional arguments are absent, no culling happens.

```fortran
subroutine get_connected_faces (nface, xfnhbr, fnhbr, ncomp, xcomp, comp)
  integer, intent(in) :: nface
  integer, intent(in) :: xfnhbr(:), fnhbr(:)     ! (allocatable dummies are also acceptable)
  integer, intent(out) :: ncomp
  integer, allocatable, intent(out) :: xcomp(:), comp(:)
```
This returns the connected components of the dual graph. Only positive `fnhbr` entries count as links; zero and negative entries are ignored. `ncomp` is the number of components. `xcomp` has size `ncomp+1`, with `xcomp(1) = 1` and `xcomp(ncomp+1) = nface+1`. `comp` has size `nface` and is a permutation of `1..nface`. The faces of component `n` are `comp(xcomp(n):xcomp(n+1)-1)`, and every component is non-empty. The order of the components, and of the faces within each component, is up to you.

## Example

Take a 2x2 patch of quads on nodes 1..9, with `xface = [1,5,9,13,17]` and `fnode = [1,2,5,4, 2,3,6,5, 4,5,8,7, 5,6,9,8]`. The result is `xfnhbr = [1,5,9,13,17]`, `fnhbr = [0,2,3,0, 0,0,4,1, 1,4,0,0, 2,0,0,3]` and `stat = 0`, with one connected component.

## Constraints and grading

- There is **no internet access**.
- The CMake configure step does not work for this historical tree in the provided environment. Compile and test your modules directly, for example with `gfortran-11 -cpp` and `-I src/tools/RadE` for `f90_assert.fpp`. GNU Fortran rejects BOZ literals in `parameter` initializations unless `-fallow-invalid-boz` is passed; either style is accepted.
- The new modules may depend on intrinsic modules, `kinds`, `cell_topology`, and each other. They must not pull in MPI or heavyweight Truchas modules such as logging or parallel communication, because they will be compiled standalone.
- A **hidden check** that you cannot read grades your work. It compiles these modules with gfortran and links a test program against exactly the module, type, component and procedure names and argument names given above. It then checks `get_edge_nodes`, the hash properties, `get_neighbors` results, the exact `xfnhbr`/`fnhbr`/`stat` output for several hand-built enclosures, and the connected components. The enclosures include open patches, mixed tri/quad, a closed cube, folds with `max_angle` culling, non-manifold edges and inconsistent orientations, and a larger scrambled mesh. Negative tag values and component ordering are only compared up to relabeling.
