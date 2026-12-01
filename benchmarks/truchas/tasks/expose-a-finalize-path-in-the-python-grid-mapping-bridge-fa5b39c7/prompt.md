# Add a finalize routine to the Python grid-mapping bridge

Truchas ships a Python package (under `src/python/`) that reads Truchas HDF5
output and writes Truchas restart files. It can also write a *mapped* restart:
`truchas.TruchasMappedData(h5_file, exodus_mesh_file, ...)` maps the output
fields onto a different ExodusII mesh using the Fortran grid mapper, which is
reached through ctypes (`libgridmap`, built from the Fortran wrapper in
`src/python/grid_mapping/`). Restart files are written through the small
ctypes Fortran-I/O helper in `src/python/fortran_write/` (`libfwrite`).

When the grid mapper is first used it initializes the parallel environment
(PGSLib/MPI) and Truchas logging services (which open a `grid-mapper.log` file
in the current directory). Nothing currently tears this down, and the Fortran
unit that a restart file is written to is never closed. As a result, a Python
script that writes a (mapped) restart and then goes on to launch Truchas on
that restart file cannot cleanly shut down the parallel environment, and the
restart file is not guaranteed to be complete on disk when `write_restart`
returns.

## Requirements

1. **Restart file is closed when writing finishes.** When
   `TruchasData.write_restart(outfile, series_id)` returns (for both plain
   `TruchasData` and `TruchasMappedData` objects), the Fortran unit used for
   the restart file must have been closed, so the file is no longer held open
   by the process and its full contents are on disk — i.e. the file is a
   complete, valid Fortran sequential-unformatted restart file at that moment,
   with no data still buffered. The file contents themselves must be unchanged
   from what is written today.

2. **Grid-mapping finalize routine.** Add a C-callable routine to the Fortran
   grid-mapping wrapper that is given the mapper handle returned by
   initialization and:
   - releases the mapper object, and
   - if this library initialized the parallel environment, shuts it down:
     finalize Truchas logging services (closing `grid-mapper.log`) and halt
     parallel communication (so that MPI is finalized). It must not try to
     tear the environment down again if it has already been torn down.

   Expose it through the ctypes bindings in the grid-mapping Python module.

3. **Python API.** `TruchasMappedData` must gain a public, no-argument method
   **`finalize()`** that invokes the routine above for that object's mapper.
   After `finalize()` returns, `MPI_Finalized` must report true in the calling
   process and `grid-mapper.log` must no longer be open in the process.

Existing behaviour (mapping, `write_restart` contents, the `write-restart.py`
utility) must otherwise be preserved.

## Notes

- Example data for trying this out: `test/ds11/ds11_golden/ds11.h5` (Truchas
  output) mapped onto `test/ds11/ds11.g` (ExodusII mesh).
- The third-party libraries baked into this container are newer than this
  source snapshot expects, so the stock configure/build of the full Truchas
  tree may not succeed unmodified. You are not required to get a full build
  working; do not commit environment workarounds to unrelated parts of the
  tree. Your change will be built and exercised by the grader.
- There is no internet access.
- Your work will be graded by a hidden automated check that you cannot read.
  It builds the Python bridge libraries from your tree and exercises
  `write_restart` and `TruchasMappedData.finalize()` as described above.
