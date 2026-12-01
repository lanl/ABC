# Update scorpio for HDF5 1.10+ compatibility

Truchas writes its HDF5 output file through the high-level Fortran module
`truchas_h5_outfile` (in `src/truchas/truchasio/`), which sits on top of a
Fortran wrapper type, ISO_C_BINDING interfaces, Truchas-side C extensions, and
the vendored **scorpio** C library (`src/packages/scorpio/`), which in turn calls
HDF5.

This container ships **HDF5 1.14** (prebuilt under `/opt/truchas-tpl`). Since
HDF5 1.10, an HDF5 object identifier (`hid_t`) is a **64-bit** integer
(`int64_t`), and real identifier values no longer fit in 32 bits. When Truchas
writes its output file against this HDF5, the output layer breaks: HDF5 prints
diagnostics such as "not a group ID" / "not a dataset ID" (from `H5Gclose`,
`H5Lcreate_soft`, `H5Dwrite`, ...), soft links are not created, and writing
probe data crashes the program (segfault). The output file is unusable.

## What you must do

Fix the Truchas HDF5 output path so that it works correctly with HDF5 1.10 and
later (and in particular with the HDF5 1.14 installed here). Every place where an
HDF5 object identifier (group ID, link location ID, probe/dataset ID, simulation
group ID) is returned from or passed into C — through the scorpio C library, the
Truchas C extensions, their Fortran `bind(c)` interfaces, the `scorpio_file`
Fortran type, and the IDs stored inside the `truchas_h5_outfile` types — must
carry the identifier at its full 64-bit width, with C prototypes and Fortran
interfaces agreeing exactly. Arguments that are not HDF5 identifiers (the scorpio
file handle, dimension counts, dimension arrays, etc.) are plain C `int` today
and must remain consistent between C and Fortran.

Keep the public interface of `truchas_h5_outfile` unchanged: the public types
`th5_file`, `th5_mesh_group`, `th5_sim_group`, `th5_seq_group`, `th5_probe`
and their public type-bound procedures (`open`, `close`, `add_unstr_mesh_group`,
`add_sim_group`, `write_coordinates`, `write_connectivity`, `add_mesh_link`,
`write_attr`, `create_probe`, `next_seq_group`, `write_dist_array`,
`write_repl_data`, `write_dataset_attr`, `write_data`) must keep their names and
existing argument lists as seen by callers. Do not modify the installed HDF5 or
anything under `/opt`.

## Required behaviour

After your change, a serial MPI program that uses `truchas_h5_outfile` to:

- open a file, add an unstructured mesh group, write node coordinates and
  connectivity;
- add one or more simulation groups (`/Simulations/<name>` with its
  `Non-series Data`, `Series Data`, `Probes` subgroups), create the `Mesh` soft
  link to `/Meshes/<mesh name>`, write simulation attributes;
- create several probes, write additional rows to them, and write probe
  attributes;
- create several `Series <n>` groups with their `cycle` / `sequence number` /
  `time` attributes and write distributed arrays into them;
- close the file;

must run to completion with exit status 0, emit **no** HDF5 error diagnostics
(no `HDF5-DIAG` output), and produce a file with exactly the expected layout and
data (e.g. `/Simulations/<name>/Mesh` is a soft link resolving to
`/Meshes/<mesh name>`, probe datasets contain the initial row followed by every
appended row, series groups carry the correct attributes and data).

## How it will be graded

A hidden check you cannot read will grade your work. It configures the tree with
`/opt/truchas-tools/configure-truchas.sh Release`, builds only the
`truchas_io` library target (`/opt/truchas-tools/build-truchas.sh --target
truchas_io`, which also builds scorpio and pgslib), compiles and links a small
MPI Fortran driver against the `truchas_h5_outfile` module and those libraries,
runs it on one rank, and inspects the resulting HDF5 file with h5py.

## Environment notes

- There is **no internet access**.
- This is an old (2019) tree. Some issues unrelated to this task exist in this
  container, and the grader works around them itself; you do not need to fix them
  (and should not rely on fixing them):
  - the configure script expects `config/linux-gcc.cmake` (this tree has
    `config/gcc-opt.cmake` instead);
  - CMake requires the Python `scipy` module, which is not installed;
  - the bundled CMake find-modules may not locate this container's HDF5 library
    (`/opt/truchas-tpl/lib/libtruchas-hdf5.so`) or Exodus (`libexodus.so`)
    without hints;
  - the full `truchas` executable does not compile with this container's
    gfortran-11 (compiler errors unrelated to I/O). Only the `truchas_io` target
    and its dependencies matter.
- To build locally you can, for example, use your own build directory via
  `TRUCHAS_SOURCE_DIR` / `TRUCHAS_BUILD_DIR` and provide a temporary
  `config/linux-gcc.cmake` and a stub `scipy` module on `PYTHONPATH`. The h5py
  Python module and `/opt/truchas-tpl/bin/h5dump` are available for inspecting
  output files; MPI Fortran programs can be compiled with
  `OMPI_FC=gfortran-11 mpif90`.
