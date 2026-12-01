# Add `nearest_cell` / `nearest_node` methods to the `unstr_mesh` type

Truchas is a parallel (MPI) multiphysics code. Its distributed unstructured mesh
type, `unstr_mesh` (module `unstr_mesh_type`, under `src/truchas/distributed_mesh/`),
is partitioned across processes. Each process stores a local mesh where on-process
entities come first: nodes `1:nnode_onP` and cells `1:ncell_onP` are owned by that
process, and the rest (up to `nnode` / `ncell`) are off-process ghost copies owned by
other processes. Node coordinates are `this%x(:,j)`. Cell `j`'s nodes are
`this%cnode(this%xcnode(j):this%xcnode(j+1)-1)`.

We need two new **type-bound functions** on `unstr_mesh`. They are for setting up
solution probes, which need to find the mesh cell or node closest to a user-given
point. (This is ref #282.)

## Interface

```fortran
integer :: n
n = mesh%nearest_cell(point)
n = mesh%nearest_node(point)
```

- `point` is a `real(r8)` rank-1 array (assumed shape) giving the query point's
  coordinates. Its size equals the mesh's spatial dimension (`size(this%x,dim=1)`,
  which is 3). You may assert this.
- Each returns a default `integer`.
- The binding names must be exactly `nearest_cell` and `nearest_node`, so the calls
  above work on a `type(unstr_mesh)` variable (or pointer).
- These are **collective**: every process calls them with the same `point`.

## Required behaviour

**`nearest_cell(point)`** finds the cell of the *whole global mesh* whose
**centroid** is nearest to `point` in Euclidean distance. A cell's centroid here is
the plain arithmetic mean of its node coordinates. The cell does not have to contain
the point. A point outside the mesh still gets the nearest cell.

**`nearest_node(point)`** finds the node of the whole global mesh whose coordinates
are nearest to `point` in Euclidean distance.

Both functions return the same way:

- On the **one** process that owns the nearest entity, return that entity's **local
  on-process index**. That is a value in `1:ncell_onP` (cells) or `1:nnode_onP`
  (nodes).
- On **every other process**, return `0`.
- Exactly one process in the communicator returns a nonzero value. Off-process ghost
  entities must never be returned. Each entity counts only on the process that owns
  it.
- **Ties** (several entities at exactly the same minimum distance) go to the entity
  with the **least global index**. Truchas numbers each process's owned entities as
  one contiguous block of global indices, in rank order. So this is the same as
  picking the lowest-ranked process that has a minimiser, then the least local index
  on that process.
- Use the centroid formula above. Do not rely on `cell_centroid` or any other
  geometry array that must be set up beforehand (for example by
  `init_cell_centroid`). The functions must work on a freshly built mesh without any
  prior initialisation calls.
- Inter-process communication should use Truchas's existing `parallel_communication`
  facilities (`collate`, `broadcast`, `global_*` reductions, `nPE`, `this_PE`,
  `is_IOP`, …), not raw MPI.

## How it will be checked

A hidden test grades your solution. You cannot read it. It:

- Compiles a small Fortran program against the distributed-mesh modules. The program
  builds meshes with `new_unstr_mesh` from Exodus files that are already in the
  repository: a 2-D-like hex mesh and a mixed hex/tet/wedge/pyramid mesh. It uses
  the block partitioner on 1, 2, 3 and 4 MPI ranks.
- Calls `mesh%nearest_cell(p)` and `mesh%nearest_node(p)` for many query points:
  points exactly on nodes, points exactly on cell centroids (exact ties), interior
  and exterior points.
- Checks the results against a brute-force search over the collated global mesh. It
  checks the "one owner returns the local index, all others return 0" contract, the
  range of the returned local index, and the least-global-index tie-break.

The test uses the gfortran 11 toolchain in this container, in a Release
configuration (assertions compiled out), with `-fimplicit-none
-ffree-line-length-none`. Your code must compile cleanly there. This historical
source tree may not configure or fully build with the container's helper scripts
(`/opt/truchas-tools/*.sh`) without local adjustments. Any such adjustments are your
own business. Do not commit build-system hacks as part of the solution. Only the
source change to the mesh type is expected.

## Constraints

- No internet access.
- Do not change the meaning of existing `unstr_mesh` components or methods.
