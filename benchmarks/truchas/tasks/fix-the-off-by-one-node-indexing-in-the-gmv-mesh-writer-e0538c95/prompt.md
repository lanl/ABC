# Fix off-by-one node numbering in `write-gmv.py`

Truchas ships a Python post-processing utility, `write-gmv.py` (source:
`src/python/bin/write-gmv.py.in`, configured by CMake), that converts a Truchas
HDF5 output file (`.h5`) into GMV files: a mesh file `<base>-mesh.gmv` plus
per-series data files `<base>-data.gmv.NNNN`. It supports ASCII output (default)
and binary `ieeei4r8` output (`-b`).

## The bug

The mesh file written by `write-gmv.py` has incorrect cell connectivity. GMV
numbers nodes starting at **1** (node `k` is the k-th node listed in the
`nodes` record, `k = 1..nnode`), but the cell records (`ptet4`, `ppyrmd5`,
`pprism6`, `phex8`) currently emit 0-based node indices. As a result every cell
references the wrong nodes, node index `0` (nonexistent in GMV) appears, and
the last node is never referenced. (This was reported as issue #435.)

## Required behaviour

- In both ASCII and binary mode, every cell record in the `-mesh.gmv` file must
  list its vertices using GMV's 1-based node numbering, consistent with the order
  in which nodes are written in the `nodes` record of the same file. Across a
  mesh, node indices therefore range over `1..nnode`.
- Everything else about the output must be unchanged: the file layout, the
  node coordinates and their order, the cell order, the cell type chosen for
  each cell (`ptet4`/`ppyrmd5`/`pprism6`/`phex8`), the vertex count and the
  vertex ordering within each cell record, and the data files.
- Do **not** change the semantics of `TruchasData.cell_node_map()` in the
  `truchas` Python package: it must keep returning 0-based node indices, since
  other consumers (centroid computation, restart writing, mapped data, etc.)
  rely on that. Calling it repeatedly must keep returning the same values.

## Notes

- No internet access is available.
- Your work will be graded by a hidden automated check that you cannot read. It
  runs the (configured) `write-gmv.py` on golden `.h5` files from the `test/`
  tree in both ASCII and binary mode, parses the generated mesh files, and
  compares the connectivity against the expected 1-based connectivity; it also
  checks that `cell_node_map()` remains 0-based.
