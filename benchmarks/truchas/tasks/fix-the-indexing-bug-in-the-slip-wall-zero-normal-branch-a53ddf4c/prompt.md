# Fix indexing error in `gradient_cf_vector`

Truchas's new flow solver (`src/truchas/flow/`) has a routine, `gradient_cf_vector`
(reached through the generic `gradient_cf` in the `flow_operators` module), that
computes the face-centred gradient of a cell-centred vector field `x(:,cell)`
(e.g. velocity). It returns `g(:,d,j)`, the gradient of component `d` at face `j`.
It is used to build the viscous stress at faces.

At free-slip ("zero normal") boundary faces, passed in through the optional
`zero_normal_bc` argument (a `bndry_func` whose `index(:)` lists the boundary faces),
the routine produces wrong results because of indexing errors in that branch.
Find and fix them.

## Required behaviour

Mesh conventions (from `unstr_mesh`): `mesh%normal(:,j)` is the **area-weighted**
normal of face `j` (its length equals `mesh%area(j)`); it is indexed by face. For a
boundary face `j`, `mesh%fcell(1,j)` is the adjacent (interior) cell `n` and
`mesh%fcell(2,j) = 0`. The gradient coefficients `ds(:,j)` are those set up by
`flow_operators_init` (for a boundary face, `ds = (face_centroid(:,j) - cell_centroid(:,n)) / |face_centroid(:,j) - cell_centroid(:,n)|^2`).

For every face `j` listed in `zero_normal_bc%index`, with `n = mesh%fcell(1,j)`
and unit face normal `nhat = mesh%normal(:,j) / mesh%area(j)`:

- `v = x(:,n) - (x(:,n) . nhat) * nhat` (the adjacent cell's value with its
  wall-normal component removed, i.e. its tangential projection onto face `j`),
- `g(:,d,j) = ds(:,j) * (v(d) - x(d,n))` for each component `d = 1..3`.

The result must hold for arbitrary face/cell numbering and arbitrary face
orientations (not just axis-aligned meshes), and for any number/order of slip faces.
All other behaviour of `gradient_cf_vector` (interior faces, Dirichlet faces,
`face_t`/`non_regular_default` handling) and of the rest of `flow_operators` must
remain unchanged, and the public interfaces of the module must not change.

## Notes

- Keep the fix inside `src/truchas/flow/flow_operators.F90`; do not add new module
  dependencies to that file.
- The full Truchas CMake build cannot be configured at this revision in this
  environment (the helper scripts under `/opt/truchas-tools` expect a newer tree).
  `gfortran-11` is available if you want to compile individual source files.
- There is no internet access.
- Your solution will be graded by a hidden automated check that you cannot read; it
  exercises `gradient_cf` on a vector field with slip (and Dirichlet) boundary faces
  and compares against the formula above to tight floating-point tolerance
  (relative ~1e-11).
