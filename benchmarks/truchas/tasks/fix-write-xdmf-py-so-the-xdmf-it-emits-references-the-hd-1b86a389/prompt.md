# Fix `write-xdmf.py` bugs

Truchas ships a small Python post-processing utility, `src/python/bin/write-xdmf.py.in`
(installed as `write-xdmf.py`). Given a Truchas HDF5 output file `NAME.h5`, it writes an
XDMF file `NAME.xmf` next to it (same directory, same stem) whose `<DataItem Format="HDF">`
elements point into the HDF5 file using the `file:/dataset/path` convention, so that
ParaView/VisIt can read the results. It has two bugs to fix:

1. **Calling write-xdmf on an h5 file in a different directory does not work.**
   When the script is invoked with a path such as `../results/run.h5` or
   `/abs/path/run.h5`, the `.xmf` is written next to the `.h5`, but the file part of every
   HDF5 reference inside it carries the path exactly as typed on the command line. XDMF
   readers resolve those references relative to the `.xmf` file's own location, so the
   result is broken. Fix it so that every HDF5 `DataItem` reference — node coordinates,
   element connectivity, and every field of every time series — names the HDF5 file by
   its bare file name (e.g. `run.h5:/Simulations/MAIN/...`), i.e. a reference that
   resolves correctly relative to the directory containing the `.xmf`. This must hold
   regardless of the current working directory and whether the argument is a relative
   or absolute path. The part after the `:` (the dataset path inside the HDF5 file) and
   the rest of the generated XDMF must stay as they are now; invoking the script on a file
   in the current directory must keep working.

2. **Calling write-xdmf with bad arguments produces an ugly traceback instead of a nice
   error message.** In each of the following cases the script must not let an uncaught
   Python exception (traceback) escape; instead it must print a usage message containing
   the word `Usage` (case-insensitive is fine; stdout or stderr is fine), e.g.
   `Usage: write-xdmf.py hdf5_file.h5`:
   - no arguments;
   - more than one argument;
   - `-h` or `--help` as the sole argument;
   - a path to a file that does not exist — additionally print a diagnostic that includes
     the offending path as given on the command line (e.g. `"foo.h5" is not a valid HDF5
     file.`), and do not create any `.xmf` file;
   - a path to an existing file that is not a valid HDF5 file — same: a diagnostic that
     includes the path as given, plus the usage message, and no `.xmf` output.

   The exact wording and the exit status in these error cases are up to you.

The script must remain runnable as `python3 src/python/bin/write-xdmf.py.in <file.h5>`
directly from the source tree (it uses only the standard library and `h5py`).

## Constraints

- There is no internet access; do not try to install packages.
- Your work will be graded by a hidden automated check that you cannot read. It runs the
  script on Truchas-layout HDF5 files located in other directories and on the bad-argument
  cases above, and inspects the generated `.xmf` and the script's output.
