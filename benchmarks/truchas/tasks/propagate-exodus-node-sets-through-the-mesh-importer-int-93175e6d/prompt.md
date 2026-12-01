# Add Exodus node sets to the `dist_mesh` derived type

The Truchas source tree is in your workspace. Its distributed-mesh layer (`src/truchas/distributed_mesh/`) reads an Exodus II mesh through the mesh importer and builds the distributed hex mesh (`create_dist_hex_mesh`). Side sets already make it through this path: they end up as the per-face bitmask `face_set_mask` in the `dist_mesh` type. Node sets do not. The Exodus reader loads them into the Exodus mesh object, but they are thrown away and nothing reaches `dist_mesh`.

Your job is to add node sets from Exodus to the `dist_mesh` derived type, using the same approach the code already uses for side sets.

## Required behaviour

1. **Importer.** The mesh importer's `external_mesh` object must keep the Exodus node-set data it reads. Node indices in the Exodus file are 1-based external node numbers. A mesh with no node sets must work as well; treat it as zero node sets. Destroying an `external_mesh` must release the node-set data.

2. **New `dist_mesh` component.** Add a public component `node_set_mask` to the `dist_mesh` type in module `distributed_mesh`:
   - it is a rank-1 array of **default `integer`** (not the `bitfield` type), defined after `create_dist_hex_mesh` returns;
   - its size is `nnode`, the local node count including off-process nodes, and it is indexed by local node number, just like `x(:,j)` and `xnode(j)`.
   - It must also be freed when the `dist_mesh` is destroyed.
   - You may also add an integer array of node-set IDs (for example `node_set_ID`). This is optional and is not graded.

3. **Bit meaning.** Number the node sets `k = 1, 2, …, N` in the order they appear in the Exodus file. This is the order of the `ns_prop1` ID array, not sorted by ID. For every local node `j`:
   - **bit `k`** (`btest(node_set_mask(j), k)`), for `k ≥ 1`, is set **exactly** when node `j` belongs to the k-th node set;
   - **bit 0** is set **exactly** when node `j` lies on the boundary of the global domain, meaning it is a vertex of at least one boundary face. A boundary face is one that has bit 0 set in `face_set_mask`; for an ordinary conforming mesh these are the faces that belong to only one cell;
   - all other bits are zero. A node that is in no node set and not on the boundary has mask value 0.

   Truchas renumbers (partitions and reorders) the nodes internally. The mask must be correct for the **internal** node numbering. In other words, the node with local index `j` corresponds to external (Exodus) node `xnode(j)`, and its membership bits must be those of Exodus node `xnode(j)`.

4. **Parallel handling.** Build the mask on the IO process and distribute it in the same way as `face_set_mask` (collated array, distribute, then gather the off-process values). Off-process entries must therefore be valid too.

5. **Limit on the number of node sets.** A default 4-byte integer leaves bits 1…`bit_size(0)-1` (1…31) for node sets. Meshes with up to 31 node sets must work. A mesh with **more** than `bit_size(0)-1` node sets must cause a fatal error during distributed-mesh creation, before `create_dist_hex_mesh` returns, for example through the existing `INSIST` mechanism. It must not silently drop or wrap bits.

Only the hex-mesh path (`create_dist_hex_mesh`) is required. The tet path does not need to change. Keep the existing behaviour of everything else, including side sets, `face_set_mask`, `xnode` and `x`, and keep the existing public interfaces `import_exodus_mesh(path, mesh)`, `create_dist_hex_mesh(this, mesh)` and `destroy(...)`.

## How it will be graded

A hidden check that you cannot read grades your work. In outline, it:

- compiles the Truchas Fortran sources this path needs (the distributed-mesh, Exodus and utility modules plus serial PGSLib) **directly with `gfortran-11`**, with assertions enabled, running serially on one process. Your code must therefore be standard Fortran that gfortran 11 accepts. Note that the CMake helper `/opt/truchas-tools/configure-truchas.sh` may not configure this older tree;
- links a small driver that calls `import_exodus_mesh`, then `create_dist_hex_mesh`, then `destroy` on the `external_mesh`, and then reads `nnode`, `nnode_onP`, `xnode`, `x` and `node_set_mask` from the resulting `dist_mesh`;
- runs it on hex Exodus meshes based on `src/truchas/exodus/Test/cubit9-hex-mesh.exo`, using various node-set configurations: the file's own sets, none, a single set, overlapping sets with arbitrary IDs, 31 sets, and more than 31 sets. It compares every node's mask against the definition above.

There is no internet access.
