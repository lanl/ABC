# Check if fresh restarts are needed before generating for parameter studies

Truchas ships a Python post-processing package in `src/python/truchas/`. Its
`TruchasStudy` class drives parameter studies on top of a `TruchasDatabase`
(a cache mapping each parameter/replacement dictionary to a stored Truchas run,
whose HDF5 output is accessed through `TruchasDatabase.truchas_output(r)`, a
`TruchasData` object with a `.filename` attribute giving the path of the `.h5`
output file).

`TruchasStudy.write_restarts(replacements, restart_filename_generator="{}.restart", restart_writer=...)`
generates restart files from the database. Currently it skips any replacement
set whose restart file (named `restart_filename_generator.format(identifier)`)
already exists on disk. That is wrong when a simulation has been re-run (its
HDF5 output replaced in the database) after the restart was written: the old,
stale restart is silently kept.

## Required behaviour

For each replacement set `r` passed to `write_restarts`, a restart file must be
(re)generated — i.e. `restart_writer(output, restart_filename)` is called for it — if and only if:

1. the restart file does not exist, **or**
2. the restart file exists but its modification time is **older** than the
   modification time of the HDF5 output file (`.h5`) stored in the database for
   `r` (the file named by `self._tdb.truchas_output(r).filename`).

If the restart file exists and is newer than that HDF5 output file, it must be
left untouched (the writer must not be called for it). Compare against the
modification time of the HDF5 output *file* itself, not its directory or the
database index.

Everything else about `write_restarts` must keep working as before: the same
signature and defaults, the existing assertion that every replacement set is in
the database, the restart filename convention, and generation through the
supplied `restart_writer` (a module-level function of `(TruchasData, filename)`,
run via `multiprocessing`). Factor the "is a fresh restart needed?" decision into
a small helper method on `TruchasStudy`.

## Notes

- This is a pure-Python change; no Fortran rebuild is needed.
- There is no internet access.
- Your solution will be graded by a hidden check that you cannot read. It
  exercises `write_restarts` against a real `TruchasDatabase` with controlled
  file modification times, covering missing, up-to-date and stale restart files.
