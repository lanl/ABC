# Code cleanup in unstr_mesh initialization: remove the duplicate connectivity-flattening helper

## Background

Truchas builds its distributed unstructured mesh (`unstr_mesh`) from an ExodusII
mesh. The mesh is read into an `exodus_mesh` object (module `exodus_mesh_type`,
`src/truchas/exodus/exodus_mesh_type.F90`). That happens only on the IO process.
On every other process the `exodus_mesh` object is just default-initialized:
`num_elem = 0`, `num_eblk = 0`, and the element-block array `eblk` is **not
allocated**.

The `exodus_mesh` type already has a type-bound subroutine

```fortran
call this%get_concat_elem_conn(xconnect, connect)   ! integer, allocatable, intent(out) :: xconnect(:), connect(:)
```

It concatenates the per-element-block connectivity into a packed ragged array:
`connect(xconnect(j):xconnect(j+1)-1)` is the node list of element `j`.
Elements are numbered consecutively block by block, in block order. Within an
element, nodes keep the order of the block's `connect(:,k)` column.

The mesh factory module `unstr_mesh_factory`
(`src/truchas/distributed_mesh/unstr_mesh_factory.F90`) does not call this
procedure. Instead it has its own private auxiliary subroutine,
`get_cell_node_connectivity`, which does the same thing. The only difference is
that it also works on non-IO processes, where it returns a dummy
zero-element result. The existing `get_concat_elem_conn` cannot be used there
because it faults (it touches the unallocated `eblk`) on a default-initialized
mesh.

## What to do

1. **Make `exodus_mesh%get_concat_elem_conn` handle a default-initialized
   (0-element) mesh gracefully.** If the mesh has `num_elem == 0`, including a
   freshly default-initialized `type(exodus_mesh)` whose `eblk` is unallocated,
   the procedure must return normally with:
   - `xconnect` allocated, of size 1, with `xconnect(1) == 1`;
   - `connect` allocated, of size 0.

   It must decide this from the mesh object itself. It must not query
   MPI/parallel state, and `exodus_mesh_type` must not gain dependencies on
   other Truchas modules (it currently depends only on intrinsic modules).
   Calling the procedure repeatedly with the same output arrays must work.

2. **Leave behaviour unchanged for ordinary non-empty meshes**, including
   multi-block, mixed-element meshes (e.g. hex, tet, and wedge blocks in one
   mesh). In that case `size(xconnect) == num_elem + 1`, `xconnect(1) == 1`,
   `xconnect(j+1) - xconnect(j)` is the node count of element `j`, and
   `connect` holds exactly the blocks' connectivity, concatenated as described
   above.

3. **Remove the duplicate.** Delete the private subroutine
   `get_cell_node_connectivity` from `unstr_mesh_factory.F90`. Have the factory
   call the `exodus_mesh` type-bound procedure `get_concat_elem_conn` instead,
   on all processes. No reference to `get_cell_node_connectivity` should remain
   in that file. The public interface of `get_concat_elem_conn` (name, argument
   order, argument types/intents) must stay as it is.

## Constraints

- There is no internet access.
- You will be graded by a hidden automated check that you cannot read. It
  exercises `get_concat_elem_conn` directly on default-initialized and
  non-empty `exodus_mesh` objects, and inspects `unstr_mesh_factory.F90` for
  the deduplication described above.
