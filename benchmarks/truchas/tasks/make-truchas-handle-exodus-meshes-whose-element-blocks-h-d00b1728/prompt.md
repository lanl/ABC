# Truchas: handle non-unique / offset Exodus element-block IDs in mixed-element meshes

## Background

When Cubit exports a mixed-element mesh, it splits each user-defined element
block into several Exodus element blocks, one per element type. It gives them
IDs derived from the user's block ID by adding large offsets. For example, the
mesh `test/3d-ss-hc-linear-mixed/cube-mixed.g` was built with a single user
block (`block 1 volume all`). The Exodus file nevertheless contains four element
blocks:

| file order | element type | # elements | Exodus block ID |
|---|---|---|---|
| 1 | HEX     | 16  | 1      |
| 2 | TETRA   | 211 | 10001  |
| 3 | WEDGE   | 48  | 200001 |
| 4 | PYRAMID | 24  | 100001 |

Truchas treats these as four unrelated blocks. Anything that refers to block 1,
such as a `BODY` with `surface_name = 'from mesh file'` and
`mesh_material_number = 1`, or a cell set with ID 1 on the new unstructured
mesh, therefore covers only the 16 hex cells instead of the whole domain.

## What to implement

### 1. New MESH namelist variable `EXODUS_BLOCK_MODULUS`

- Namelist: `MESH`. Variable name: `exodus_block_modulus` (Fortran namelist
  input, so case-insensitive). Type: default `integer`, scalar.
- Default: `10000`.
- Valid range: `>= 0`. A **negative** value is an input error. It must
  terminate Truchas through the normal fatal-error path (`TLS_fatal`, which
  exits with a non-zero status) while the MESH namelist input is being
  processed, i.e. inside the MESH-namelist input routine
  (`MESH_INPUT` in `mesh_input_module`). It must not wait until the mesh is read
  or built. This check is required at least when a `mesh_file` is specified,
  which is the case the hidden check exercises.
- The value must be made available on all MPI ranks, like the other MESH
  variables.

### 2. Semantics: reduce block IDs modulo the modulus

When the modulus `M` is **positive**, every Exodus element-block ID `id` read
from the mesh file is replaced by `modulo(id, M)`. Any blocks that end up with
the same ID are then treated as one block. When `M = 0`, IDs are used exactly as
they appear in the file. Examples:

- `cube-mixed.g` with the default `M = 10000`: IDs 1, 10001, 200001, 100001 all
  become 1. The whole mesh (299 cells) is block / cell set 1.
- `cube-mixed.g` with `M = 100000`: IDs become 1, 10001, 1, 1. Block 1 has
  16+48+24 = 88 cells and block 10001 has 211 cells.
- `cube-mixed.g` with `M = 0`: four blocks 1, 10001, 200001, 100001 with
  16, 211, 48, 24 cells.

Logging an informational message for each block whose ID is changed (for
example "element block 10001 merged with block 1") is encouraged but not
required. Its wording is up to you.

This reduction must be applied consistently to **both** mesh paths in Truchas:

1. **The legacy mesh** read by `MESH_READ` (`mesh_input_module`). The per-cell
   block ID it stores (`Mesh(:)%CBlockID`, which `BODY` /
   `mesh_material_number` matching uses) must be the reduced ID.
2. **The new distributed unstructured mesh** (`unstr_mesh`) created by the mesh
   manager / unstructured-mesh factory from the `MESH` namelist. Its cell sets
   are derived from the element blocks, and their IDs must be the reduced IDs.

   - The value enters the mesh manager's per-mesh parameter list. For the main
     mesh, this happens when the MESH namelist data is transferred into it. It
     is then passed to the mesh factory.
   - The parameter-list form of `init_mesh_manager(params)` (used by unit tests;
     each sublist describes one mesh and already accepts keys such as
     `'mesh-file'` and `'coord-scale-factor'`) must accept a new optional
     integer parameter named **`'exodus-block-modulus'`** with the same meaning.
   - If a mesh's parameter list has **no** `'exodus-block-modulus'` entry, no
     reduction is performed. IDs stay as in the file. Only the MESH namelist
     supplies the default of 10000.

### 3. Cell sets must tolerate duplicate block IDs

After reduction, several Exodus element blocks can share one ID, so building the
`unstr_mesh` cell-set data can no longer assume one cell set per element block.
It must instead satisfy:

- `cell_set_id` contains each distinct (reduced) block ID **exactly once**, with
  no duplicates. Its order is not specified, and nothing may rely on it matching
  the order of the element blocks in the file.
- For every ID in `cell_set_id`, the cells selected by the bit mask that
  `get_cell_set_bitmask([id], ...)` returns, applied to `cell_set_mask`, are
  exactly the cells of **all** element blocks whose reduced ID equals `id`.
- Every cell belongs to exactly one cell set.
- This must also hold when the file itself has repeated block IDs, or when IDs
  only become equal after reduction.

Existing public interfaces must keep their current signatures:
`MESH_INPUT(lun)`, `MESH_READ(Mesh, Vertex)`, `peek_truchas_mesh_namelists`,
`enable_mesh`, `init_mesh_manager` (both forms), `unstr_mesh_ptr`, and the
`base_mesh` components and type-bound procedures `cell_set_id`,
`cell_set_mask` and `get_cell_set_bitmask`.

## How your work is graded

Your solution is graded by a hidden automated check that you cannot read. That
check:

- compiles the mesh-input / mesh-manager / unstructured-mesh modules of your
  tree (serial),
- drives them on `cube-mixed.g`-style meshes through the MESH namelist with
  various `exodus_block_modulus` values (default, 0, positive values, and a
  negative value),
- drives them through `init_mesh_manager` with a parameter list that has
  `'exodus-block-modulus'` present or absent,
- checks the legacy per-cell block IDs, the set of `cell_set_id` values, the
  cell count of each cell set, and the fatal error for a negative modulus.

## Environment notes

- There is **no internet access**.
- This is a 2015-era tree. The container's helper scripts
  (`/opt/truchas-tools/configure-truchas.sh` etc.) expect a
  `config/linux-gcc.cmake` that this tree does not have, so a full CMake build
  of Truchas is not expected to work here. You may compile individual source
  files with `gfortran-11` to sanity-check them. Prebuilt third-party libraries
  (Exodus, NetCDF, petaca's `parameter_list_type` module, etc.) are in
  `/opt/truchas-tpl`.
