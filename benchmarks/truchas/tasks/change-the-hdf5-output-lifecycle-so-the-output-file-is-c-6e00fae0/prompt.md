# Truchas: reopen/close the HDF5 output file around each write

## Background

Truchas writes its results to an HDF5 file, `<case>_output/<case>.h5`, through the
parallel Scorpio I/O layer and its Fortran wrappers. The file's layout is:

- `/Meshes/DEFAULT`: the mesh (node coordinates, element connectivity, and their attributes).
- `/Simulations/MAIN`: the main simulation group. It contains:
  - a link to the mesh;
  - `Non-series Data`: `CELLMAP`, `BLOCKID`, `CELLPART`, `NODEMAP`, `NODEPART`, `NUMPROCS`, plus optional items such as `part1`;
  - `Series Data/Series 1`, `Series 2`, …: one group per output time, each carrying `cycle`, `time` and `sequence number` attributes and the field datasets.
- `/Simulations/EM001`, `EM002`, …: written by the induction-heating (electromagnetics) solver each time it computes and saves new Joule heat data (attribute `TIME`; datasets `FREQ`, `UHFS`, `COILS`, `MU`, `SIGMA`, `JOULE`).

Right now the output file is opened (created) once near the start of the run and stays
open until the program finishes. While a simulation is running, the file on disk is not a
valid HDF5 file that other programs can open, and the Truchas processes keep an open
handle on it the whole time.

## What to do

Change the output lifecycle so the HDF5 output file is **open only while Truchas is
actually writing to it**:

1. Create the file when the initial mesh and simulation data are written (the
   `/Meshes/DEFAULT` group, the `/Simulations/MAIN` group with its mesh link and
   non-series data). Close it as soon as that write is done.
2. For each time-step output (each new `Series N` group), reopen the **existing** file
   in read/write mode, so nothing already in it is truncated or lost. Write the series,
   then close the file again.
3. Do the same for each induction-heating Joule-heat write (each new `EMnnn`
   simulation group): reopen the existing file read/write, write, close.
4. Remove the single "open at start of run / close at end of run" handling of the
   file. No process may keep the file open for the length of the run.

This needs a "reopen an existing file for read/write" capability, which the I/O layer
does not have yet. Add it at every level the existing "open/create" operation passes
through (the C extension around Scorpio, its Fortran binding, and the Fortran file
wrapper types), and use it from the output code. How you structure this is up to you.

### Required behaviour

- **The file is closed between writes.** During time stepping, outside the moments
  when output is being written, no Truchas process (on any MPI rank) may hold an open
  file descriptor on the `.h5` output file.
- **The file is readable mid-run.** Between output writes, a separate process (such as
  Python `h5py`) must be able to open the file read-only. It must see a valid file
  containing everything written so far: the mesh group, the `MAIN` group with its
  non-series data, every `Series N` group written so far (with correct
  `cycle`/`time`/`sequence number` attributes and their datasets), and every `EMnnn`
  group written so far.
- **The layout is unchanged.** The finished file must have exactly the same structure
  and content as before your change. In particular:
  - series groups are numbered consecutively from `Series 1`, and the sequence number
    keeps counting correctly across close/reopen cycles (it does not restart);
  - `EMnnn` groups are numbered consecutively from `EM001`;
  - data written early (mesh, non-series data, earlier series, earlier EM groups) is
    still present and unchanged at the end;
  - the number of series equals the number of output times requested.
- **Works in parallel.** All of the above must hold for multi-rank MPI runs (for
  example 2 or 4 ranks).
- **Abnormal termination stays safe.** When a run aborts through Truchas' fatal-error
  path (`TLS_fatal`, which tries to close the output file), it must still end
  cleanly with a non-zero exit status, not crash, hang or report a double free. That
  must hold whether or not the file happens to be open at that moment. The output
  file left behind must be a readable HDF5 file containing every series written
  before the abort.
- **No regressions.** The existing regression tests that read back HDF5 output must
  keep passing. Examples are the induction-heating tests (`em1`, `em2`), the
  diffusion-solver tests (`ds1`), the restart tests (`RestartSuite`, which reads
  the `.h5` file to make restart files), and the microstructure test (`ustruc1`).

## Building and testing

The environment is already set up. Use the helper scripts:

```
/opt/truchas-tools/configure-truchas.sh Release     # configure (run first)
/opt/truchas-tools/build-truchas.sh                 # build (parallel)
/opt/truchas-tools/test-truchas.sh -R '<regex>'     # run selected ctest tests
/opt/truchas-tools/test-truchas.sh -N               # list tests
```

The build goes to `$TRUCHAS_BUILD_DIR` (`/tmp/truchas-build`), and the executable is
`$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu`. A full build takes a few tens of
seconds, and a single regression test takes a few seconds. You can run a deck by hand
with, for example, `mpirun -n 2 <exe> case.inp`. `python3` with `h5py` is available
for inspecting output files.

## Constraints

- There is no internet access.
- A hidden check that you cannot read will grade your work. It builds your tree and
  runs Truchas simulations, both serial and on several MPI ranks, including an
  induction-heating case and a run that aborts through `TLS_fatal`. During each run it
  checks whether the output file is held open and reads it from a separate process
  between output writes. It also checks the final file's layout and runs existing
  regression tests. Only the behaviour described above is checked. Internal names,
  how the code is structured, and log wording are up to you.
