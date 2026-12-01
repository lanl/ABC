# Fix the parallel inconsistency in the volume tracker's `flux_renorm`

Your working directory contains the Truchas source tree, a parallel (MPI) 3-D multiphysics code written mostly in modern Fortran.

## Problem

The geometric volume tracker computes per-material face flux volumes (how much of each material moves across each cell face in a time step). Its `flux_renorm` procedure then renormalizes those volumes cell by cell. If a cell would send out more of a material than it holds (that material's volume fraction times the cell volume, minus what has already left it), the routine scales that material's outgoing fluxes down. It then redistributes the face flux among the other materials that are still available.

The routine is not parallel-consistent. On a multi-rank run, each rank also holds off-process (ghost) cells, and it does not have complete, valid neighbour data for them. Per-rank work on ghost cells can give results that differ from what the owning rank computes. After `flux_renorm`, the material face flux volumes stored for ghost cells' faces do not match the values the owning rank computed. Later stages of the volume tracker therefore see inconsistent data across ranks. Serial runs are fine, but 4-rank runs give wrong answers.

Two 4-rank regression tests expose this. In `test/CMakeLists.txt` they are currently registered with the `NOT_WORKING` label:

- `htvoid1` (DIFFUSION + FLOW; compares the final temperature field `Z_TEMP` against golden data with tolerance 2e-9)
- `free-surf-flow-4` (FLOW; compares `VOF`, `Z_P` and `Z_VC` against golden data with tolerance 1e-13)

On the current tree, both tests produce errors of roughly 1e-4 to 1e-3, far outside their tolerances.

## What you must do

1. Make `flux_renorm` parallel-consistent:
   - The renormalization must be computed only for cells owned by the local rank (on-process cells).
   - Each ghost cell's per-material face flux volumes must then hold exactly the values that the owning rank computed for that cell. Get them there with a gather-boundary (halo exchange) call, as the original author did.
   - Serial behaviour must not change.
2. Re-enable `htvoid1` and `free-surf-flow-4` in `test/CMakeLists.txt`. Keep their names, scripts, processor counts (4) and other labels. Only remove the `NOT_WORKING` label.
3. Both tests must pass on 4 ranks against their **existing** golden data.

## Constraints

- Do not modify the test scripts, input decks, meshes or golden HDF5 output under `test/htvoid1/` and `test/free-surf-flow/`. Do not modify the Python test harness under `src/python/truchas/`. The check verifies these files are unchanged.
- Do not cause regressions. The FLOW- and DIFFUSION-labelled regression tests that pass now must still pass. A few tests (`free-surf-flow-old-5`, `diverging-duct-old-0`, `diverging-duct-0`) already fail in this container for unrelated reasons and are not counted.
- You have no internet access.
- A hidden check you cannot read will grade your work. It builds your tree and runs the two tests above plus the FLOW/DIFFUSION suites.

## Building and testing in this container

This 2019-era tree does not configure, build or run out of the box against the container's toolchain and third-party libraries. The incompatibilities are unrelated to this task (gfortran-11, HDF5 1.14 64-bit ids, newer petaca/hypre, no scipy, no `config/linux-gcc.cmake`).

A helper is installed that handles this. It copies your tree to `/tmp/truchas-compat/src`, applies compatibility fixes to the **copy only**, then configures, builds and runs ctest with any extra arguments you give it:

```
truchas-compat-test -R '^(htvoid1|free-surf-flow-4)$'      # build + run the two tests
truchas-compat-test -L 'FLOW|DIFFUSION' -LE NOT_WORKING     # broader suites
truchas-compat-test --no-test                               # build only
TEST_JOBS=1 truchas-compat-test -R '^htvoid1$' -VV          # verbose single test
```

It finds the source tree from `$TRUCHAS_SOURCE_DIR`, `/workspace/truchas`, or `/workspace`; you can also pass `--src DIR`. Rebuilds are incremental. Make your changes in the real source tree, not in `/tmp/truchas-compat`.
