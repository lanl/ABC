# Add new mesh partitioning options for the EM mesh (ALTMESH namelist)

## Background

In Truchas, induction-heating (electromagnetics, EM) problems use a second tetrahedral mesh, which the `ALTMESH` input namelist specifies (`ALTMESH_FILE`, `ALTMESH_COORDINATE_SCALE_FACTOR`, `GRID_TRANSFER_FILE`). In a parallel run, the cells of this simplicial EM mesh are always split across processes by calling the Chaco graph partitioner inline. There is no input control over this.

The main `MESH` namelist already supports three partitioning methods through `PARTITIONER`, `PARTITION_FILE` and `FIRST_PARTITION`. Simple partitioning routines also already exist in the code: reading a partition from a file, and a simple block partition. The EM mesh does not use any of them.

## What to do

Add the same partitioning options for the EM mesh:

1. Allow the cell partitioning of the EM mesh to be read from a disk file instead of being computed inline by Chaco.
2. Expose the existing simple **block** partitioning, which does no cell reordering, as an option for the EM mesh.

Add these new variables to the `ALTMESH` namelist. Names are case-insensitive, as usual for Fortran namelists:

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `PARTITIONER` | character string | `'chaco'` | Method used to partition the EM mesh cells: `'chaco'`, `'block'` or `'file'`. |
| `PARTITION_FILE` | character string | none | Path of the cell partition file. Required when, and only used when, `PARTITIONER = 'file'`. A path that is not absolute is relative to the directory containing the input file, the same rule `ALTMESH_FILE` uses. |
| `FIRST_PARTITION` | integer | `0` | Only used with `PARTITIONER = 'file'`. The number used in the file for the first partition: `0` for 0-based numbering, `1` for 1-based numbering. |

### Required behaviour

- **`'chaco'` (default).** Behaviour is exactly as before. An `ALTMESH` namelist that omits `PARTITIONER`, or sets it to `'chaco'`, must give the same EM mesh partition and the same results as the current code.
- **`'block'`.** Do not call Chaco. Take the EM mesh cells in mesh-file order and split them into *npe* contiguous blocks, where *npe* is the number of MPI processes. Block *k* goes to process *k*. Block sizes differ by at most one, and the first `mod(ncell, npe)` blocks get the extra cell. There is no other reordering. This is what the existing simple block-partition routine computes.
- **`'file'`.** Do not call Chaco. The file holds one integer partition number per EM mesh cell, in mesh-file cell order, separated by whitespace. A line may hold one value or many; line breaks do not matter. Values are numbered from `FIRST_PARTITION`, so with *npe* processes the valid range is `FIRST_PARTITION … FIRST_PARTITION + npe − 1`. A cell with partition number `FIRST_PARTITION + k − 1` goes to process *k*.
- With any partitioner, a serial (single-process) run must still work.
- The physical results must not depend on the partitioner chosen. The computed Joule heat on the main mesh must match the default (Chaco) run to within normal floating-point round-off, about 1e-6 relative or better.

### Input errors that must be fatal

Each of these must make Truchas stop with a fatal error, a non-zero exit status, before any EM / Joule-heat computation:

- `PARTITIONER` set to anything other than `chaco`, `block` or `file`.
- `PARTITIONER = 'file'` without a `PARTITION_FILE`.
- `PARTITIONER = 'file'` where the named `PARTITION_FILE` does not exist.
- `FIRST_PARTITION` set to anything other than `0` or `1` when `PARTITIONER = 'file'`.
- A partition file that cannot be fully read, for example because it holds fewer values than there are EM mesh cells.
- A partition file containing a value outside the valid range given above.

The wording of the error messages is up to you.

You may restructure the ALTMESH input handling as you see fit. Existing input decks that use only the old `ALTMESH` variables must keep working unchanged.

## Building and running

This is a 2016-era Truchas tree, and the third-party library stack in the image is newer than it expects. A helper is provided that copies a source tree into a scratch directory, applies toolchain compatibility shims there (your tree is not modified), and builds the parallel executable:

```
/opt/truchas-tools/compat-build-truchas.sh <truchas-source-dir> <scratch-work-dir>
```

The last line it prints is the path of the built `t-linux...` executable. Run problems with, for example, `mpirun --oversubscribe -np 4 <exe> problem.inp`. The EM regression problem in `test/em2` is a convenient example. In this environment, use `nlk_preconditioner = 'ssor'` in its `DIFFUSION_SOLVER` namelist instead of `'hypre_amg'`. The Python ctest drivers are not usable here.

## Grading and constraints

- You have **no internet access**.
- A **hidden check that you cannot read** grades your work. It builds your tree as described above and runs EM problems on several MPI processes using the `ALTMESH` options specified here. It checks that:
  - each partitioner yields the specified EM-mesh cell distribution;
  - the Joule heat is unchanged;
  - each invalid input listed above stops with a fatal error.
