# Define an internally generated mesh via the input file

Truchas currently needs an external ExodusII mesh file: the `MESH` namelist has to give `MESH_FILE`, and Truchas stops with a fatal error if it is missing. Add a way to define a simple 3-D rectilinear hexahedral mesh in the input file itself, so that a simulation can run with no mesh file.

The tree already has a generator for this kind of mesh. `create_rect_exodus_mesh` in `src/truchas/exodus/exodus_mesh_factory.F90` has a variant that takes a parameter list, with the format documented in that file's header comment (`x-axis`/`y-axis`/`z-axis` sublists, each with `coarse-grid`, `intervals` and an optional `ratio`). Nothing connects it to the input file or to the code that builds the main unstructured mesh yet. That is the job.

## Required behaviour

### MESH namelist input

When `MESH_FILE` is **not** given in `&MESH`, Truchas builds the main mesh internally from these new `MESH` namelist variables. They are derived-type namelist variables, one per coordinate axis, and are written in the input deck with `%` component syntax:

| Variable | Type | Meaning |
|---|---|---|
| `X_AXIS%COARSE_GRID`, `Y_AXIS%COARSE_GRID`, `Z_AXIS%COARSE_GRID` | real array | Coarse grid points along the axis: n+1 values, n ≥ 1, strictly increasing |
| `X_AXIS%INTERVALS`, `Y_AXIS%INTERVALS`, `Z_AXIS%INTERVALS` | integer array | Number of subintervals for each of the n coarse segments: exactly n values, each ≥ 1 |
| `X_AXIS%RATIO`, `Y_AXIS%RATIO`, `Z_AXIS%RATIO` | real array, optional | Ratio of the lengths of consecutive subintervals in each coarse segment: exactly n positive values. If omitted, every segment is split uniformly (ratio 1). |

Example:

```
&MESH
  x_axis%coarse_grid = 0.0, 1.0, 3.0
  x_axis%intervals   = 2, 3
  x_axis%ratio       = 1.0, 2.0
  y_axis%coarse_grid = -1.0, 1.0
  y_axis%intervals   = 4
  z_axis%coarse_grid = 0.0, 0.5
  z_axis%intervals   = 1
/
```

- Support at least 100 coarse segments per axis (so up to 101 coarse grid points).
- When `MESH_FILE` is absent, all three axes must be specified. Each axis needs both `COARSE_GRID` and `INTERVALS`; `RATIO` is optional.
- The mesh is the tensor product of the three axis grids. The node coordinates along an axis are built as follows. Coarse segment `[g_j, g_{j+1}]` is split into `intervals(j)` subintervals. Each subinterval is `ratio(j)` times as long as the one before it, going in the direction of increasing coordinate. The segment endpoints are exact grid points.
  Example: the x-axis above gives the nodes 0, 0.5, 1, 1+2/7, 1+6/7, 3.
  This is the subdivision `create_rect_exodus_mesh` already performs.
- The mesh is one hexahedral element block with ID 1. It has side sets 1–6 for the faces x=min, x=max, y=min, y=max, z=min, z=max, matching what the existing generator produces. Input such as `BODY` with `surface_name = 'from mesh file'` and `mesh_material_number = 1` must work with it.
- `COORDINATE_SCALE_FACTOR` (default 1, must be > 0) also applies to internal meshes. All node coordinates are multiplied by it, just as for file meshes.
- `PARTITIONER` and the partitioning options work exactly as they do for file meshes.
- The options that only make sense for an Exodus file (`EXODUS_BLOCK_MODULUS`, `GAP_ELEMENT_BLOCKS`, `INTERFACE_SIDE_SETS`) do not affect an internal mesh.
- When `MESH_FILE` **is** given, behaviour does not change. The file is read exactly as before, including the existing handling of coordinate scaling, partitioning, and mesh-file-only options.

### Input validation (fatal errors)

Invalid internal-mesh input must make Truchas stop cleanly with a fatal input error: nonzero exit status, no crash and no hang, before the simulation runs. At minimum, these cases are fatal:

- an axis with no `COARSE_GRID` given, or with fewer than 2 values (this includes leaving out an entire axis)
- `COARSE_GRID` values that are not strictly increasing (both equal and decreasing neighbours count)
- `INTERVALS` not given, or not having exactly one value per coarse segment
- any `INTERVALS` value < 1
- `RATIO` given but not having exactly one value per coarse segment
- any `RATIO` value that is not positive (for example, negative)

Message wording is up to you. A message that names the offending variable is recommended.

### Mesh construction path

The main mesh comes from the unstructured-mesh factory (`new_unstr_mesh`), which today only reads an Exodus file. It must now handle both kinds of specification:

- If the mesh parameters include a mesh file, read it as before.
- Otherwise, generate the rectilinear Exodus mesh in memory on the I/O process.
- In both cases, send the resulting serial mesh through the same partitioning, distribution and geometry setup that file meshes already use.

The internal mesh must work on any number of MPI ranks.

### Main mesh size

Some input processing asks the mesh manager for the global cell and node counts of the main mesh (`get_main_mesh_size`) before the mesh exists. One example: when processing `LINEAR_SOLVER` input, a `krylov_vectors` value larger than the number of cells is capped at that number. For a file mesh these counts come from the file. For an internal mesh they must be the exact totals:

- cells = Nx·Ny·Nz
- nodes = (Nx+1)(Ny+1)(Nz+1)

Here N is the sum of `INTERVALS` along each axis.

## How it will be graded

A hidden check that you cannot read will grade your work. It builds Truchas from your tree and runs small input decks with a short simulation and heat transport off, on one or more MPI ranks. It checks:

- the mesh written to the standard `.h5` output for internal meshes (node coordinates, cell connectivity and total volume compared with the exact tensor-product grid, with stretching ratios and `COORDINATE_SCALE_FACTOR` applied)
- that the main mesh cell count reported to `LINEAR_SOLVER` input processing is correct for an internal mesh
- that an existing Exodus mesh file still works through `MESH_FILE`
- that each invalid input listed above ends in a fatal error rather than a successful run or a crash

The order of nodes and cells, and the wording of messages, are not checked.

You have no internet access. Do not try to download or install anything.
