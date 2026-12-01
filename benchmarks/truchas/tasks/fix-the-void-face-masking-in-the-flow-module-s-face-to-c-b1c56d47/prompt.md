# Fix parallel-dependent results in the free-surface (fluid/void) flow solver

## Background

Truchas's flow solver supports free-surface problems in which part of the domain
is filled with a "void" material (a material with zero density, e.g.
`density = 0.0` together with `material_feature = 'background'`). Faces that
touch void are classified as non-regular, and they must be excluded (masked out,
given zero weight) wherever the flow operators average face quantities back to
cell centres. In particular, when the face-centred pressure gradient is
interpolated to cell centres, void faces must not contribute.

## The bug

The regression problem `test/free-surf-flow/free-surf-flow-4.inp` (a 2-D
inviscid "broken dam": water collapsing under gravity in a closed box, with void
filling the rest, mesh `mesh1.g`) gives the correct answer in serial, but gives
**different, wrong** results when run on several MPI ranks. Its ctest
registration (`free-surf-flow-4` in `test/CMakeLists.txt`) is currently labelled
`NOT_WORKING` for this reason. The results at t = 0 agree; by the final output
time (t = 1.0) the 4-rank run's VOF, cell pressure `Z_P`, and cell velocity
`Z_VC` deviate from the serial answer by roughly 1e-4 to 1e-2.

The root cause: in the cell-centred pressure-gradient interpolation, void faces
that are **off-process** (ghost faces owned by another rank but belonging to
cells this rank owns) are not masked out the way on-process void faces are.
Off-process void faces must be masked too, so that the computed fields are
independent of the number of MPI ranks.

## What you must do

1. Fix the flow code so that off-process void faces are masked out in the
   pressure-gradient face-to-cell interpolation, exactly like on-process ones.
   Results must then match the serial answer for any number of ranks.
2. Remove the `NOT_WORKING` label from the `free-surf-flow-4` test registration
   so it runs as part of the normal `FLOW` suite.
3. Do not change any physics other than this masking, and do not modify the
   golden/reference data, input deck, or mesh under `test/free-surf-flow/`.

## Acceptance criteria

Your tree will be graded by a hidden check (which you cannot read) that builds
the `truchas` executable from your tree and runs the unmodified
`free-surf-flow-4.inp` deck with `mesh1.g` on 1, 3, and 4 MPI ranks. For each
run, the output HDF5 fields are compared (after reordering cells by the
`CELLMAP` global cell ids, so partitioning order does not matter) against the
stored reference `test/free-surf-flow/free-surf-flow-4_golden/free-surf-flow-4.h5`
(which is identical to the `_pgolden` file). Required max-abs-error tolerances:

| Output series | Field | Tolerance |
|---|---|---|
| 1 (t = 0)   | `VOF` | 1e-10 |
| 1 (t = 0)   | `Z_P` | 1e-8  |
| 2 (t = 1.0) | `VOF` | 1e-10 |
| 2 (t = 1.0) | `Z_P` | 1e-10 |
| 2 (t = 1.0) | `Z_VC` (all components) | 1e-10 |

The serial run already passes before your change and must keep passing.

## Building and running in this container

This is a 2019-era tree, and it does not build directly against the container's
modern third-party libraries with the stock scripts. A helper is provided:

```
/opt/truchas-tools/legacy-build.sh [SOURCE_DIR] [WORK_DIR]
```

It copies `SOURCE_DIR` (default `$TRUCHAS_SOURCE_DIR`, i.e. your tree) into
`WORK_DIR/src` (default `/tmp/truchas-legacy`), applies build-compatibility
shims **to the copy only**, configures and builds, and prints the path of the
`truchas` executable on its last line. Re-run it after each edit (incremental
rebuilds are fast). Your own tree is never modified by it, and the grader
applies the same shims, so you do not need to make any build-compatibility
changes yourself.

Run a case with e.g.

```
cp test/free-surf-flow/free-surf-flow-4.inp test/free-surf-flow/mesh1.g /tmp/run/ && cd /tmp/run
mpirun --oversubscribe -np 4 <truchas-executable> free-surf-flow-4.inp
```

Output goes to `free-surf-flow-4_output/free-surf-flow-4.h5`; the fields are under
`Simulations/MAIN/Series Data/Series N/` and the global cell ids under
`Simulations/MAIN/Non-series Data/CELLMAP`. `python3` with `h5py` and `numpy` is
available for comparisons. (The Python-2 ctest drivers under `test/` do not run
in this container.)

## Constraints

- No internet access.
- Grading is done by a hidden check you cannot see, as described above.
