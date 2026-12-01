# Import block, node set, and side set names from Exodus

Truchas is a 3-D multiphysics code (modern Fortran, CMake + Ninja) that reads its meshes from ExodusII files. Today it reads only the integer IDs of element blocks, node sets, and side sets. The **names** that an Exodus file can store for these entities (the `eb_names`, `ns_names`, and `ss_names` variables) are ignored.

Your job is to import the element block, side set, and node set names from the Exodus mesh file and add them to the unstructured (`unstr_mesh`) and simplicial (`simpl_mesh`) mesh data structures. If the file defines no name for an entity, assign it an empty (0-length) name. For internally generated meshes, all names are empty. Nothing uses the names yet, so all existing simulation results must stay exactly the same.

## Required behaviour and interfaces

Hidden test programs compile against the built `libtruchas` and its Fortran modules. They use the interfaces below, so the module names, procedure names, component names, and component kinds must match exactly.

### 1. Serial Exodus mesh types (module `exodus_mesh_type`)

The derived types `elem_blk`, `node_set`, and `side_set` each get a new component:

```fortran
character(:), allocatable :: name
```

- `read_exodus_mesh(path, mesh, stat, errmsg)` (module `exodus_mesh_io`) must set `name` for every element block, node set, and side set in the file. The arrays `mesh%eblk`, `mesh%nset`, and `mesh%sset` keep their current order (file order).
- The value is the name stored in the file with trailing blanks and NUL padding removed. Internal characters, such as embedded spaces, are kept. For example, `"Inlet Boundary"` stays `"Inlet Boundary"`, and the component's `len()` must equal the length of the stored name.
- Names must be read at the full length stored in the file. They must **not** be cut to Exodus's default 32-character name length. A file whose name dimension holds 64-character names must produce, for example, a 55-character name intact. Use the Exodus library's support for querying the longest name length used in the database and setting the maximum name length it returns.
- If an entity has no name (a blank entry in the names variable, or no names variable at all, as in older files), `name` must be **allocated** with length 0. It must never be left unallocated.
- Meshes built in memory by the `exodus_mesh_factory` module (`create_rect_exodus_mesh`, 2-D and 3-D, and its tet refinement) must give every element block, node set, and side set an allocated, 0-length `name`.

### 2. Broadcasting a deferred-length character (module `parallel_communication`)

Only the IO process reads the mesh file, so the names must be replicated to every process. Add a new public subroutine:

```fortran
subroutine broadcast_alloc_char(scalar)
  character(:), allocatable, intent(inout) :: scalar
```

It is collective over all processes. When it returns, `scalar` on every process has the same allocation status, the same length, and the same value that it had on the IO process. Specifically:

- IO value allocated with length `n` ≥ 0: every other process ends up with an allocated `scalar` of length `n` holding that value. This must hold whether the destination was unallocated, allocated with a different length (shorter or longer), or allocated with the same length. A 0-length source must give an allocated 0-length result.
- IO value unallocated: every other process ends up with `scalar` unallocated, even if it was allocated before the call.
- On the IO process, `scalar` is left unchanged.
- It must work for any process count, including a single process.

### 3. Distributed meshes (`unstr_mesh` and `simpl_mesh`)

The common base mesh type that both `unstr_mesh` and `simpl_mesh` extend (it already holds `cell_set_id`, `face_set_id`, and `node_set_id`) gets three new components:

```fortran
type(<string-holder>), allocatable :: cell_set_name(:)
type(<string-holder>), allocatable :: face_set_name(:)
type(<string-holder>), allocatable :: node_set_name(:)
```

`<string-holder>` is a derived type of your choosing. It must have a component `character(:), allocatable :: s`, so a name is accessed as `mesh%cell_set_name(i)%s`.

When a mesh is created with `new_unstr_mesh(params, stat, errmsg)` (module `unstr_mesh_factory`) or `new_simpl_mesh(params, stat, errmsg)` (module `simpl_mesh_factory`), from either an Exodus file (`'mesh-file'` parameter) or an internally generated mesh (`'x-axis'`/`'y-axis'`/`'z-axis'` sublists), then on **every** process:

- `cell_set_name`, `face_set_name`, and `node_set_name` are allocated and have the same sizes as `cell_set_id`, `face_set_id`, and `node_set_id`.
- Entry `i` holds the name of the set whose ID is `cell_set_id(i)`, `face_set_id(i)`, or `node_set_id(i)`. Cell sets come from Exodus element blocks, face sets from side sets, and node sets from node sets. Keep in mind that the unstructured mesh's `cell_set_id` list does not necessarily follow file block order.
- Every `%s` is allocated. It holds the name read from the file, or a 0-length string where the file has no name or the mesh was generated internally.

Results must not depend on the number of MPI ranks.

Existing behaviour (IDs, masks, mesh topology, and simulation results) must not change.

## Constraints

- You have **no internet access**. Everything you need is in the source tree and in the prebuilt third-party library stack at `/opt/truchas-tpl`, which includes the ExodusII headers and library.
- Build and test with the provided helpers. Configure first:
  - `/opt/truchas-tools/configure-truchas.sh Release`
  - `/opt/truchas-tools/build-truchas.sh` (accepts `--target <name>`)
  - `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (ctest; `-N` lists the tests)
- Your work will be graded by a **hidden check that you cannot read**. It builds the tree and runs test programs that read Exodus files containing named and unnamed entities, including names longer than 32 characters, on 1 and several MPI ranks. It also runs a few existing regression tests.
