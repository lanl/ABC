# Add parameter-study drivers and output caching to a database (Truchas Python package)

Truchas ships a small Python package, `truchas` (sources in `src/python/truchas/`), used by the regression tests and by users to drive simulations: `TruchasEnvironment` runs Truchas and generates input decks from templates (`generate_input_deck`), and `TruchasData` reads a Truchas `.h5` output file. Add two new tools to this package:

1. **`TruchasDatabase`**: a directory-backed cache of finished Truchas runs, keyed by the parameter dictionary that produced each run.
2. **`TruchasStudy`**: a driver for 1-D parameter studies. It generates input decks from templates, runs Truchas only for parameter sets that are not already in the database, and writes a table of inputs and user-defined output metrics.

## Packaging requirements

- Put the classes in new modules `src/python/truchas/TruchasDatabase.py` and `src/python/truchas/TruchasStudy.py`.
- Export both from the package, so that `from truchas import TruchasDatabase, TruchasStudy` works.
- Add both files to the `PYTHON_SCRIPT_FILES` list in `src/python/CMakeLists.txt` so they are copied to the build tree and installed with the rest of the package.
- Use only the standard library plus what the package already uses (numpy, h5py).

## `TruchasDatabase(directory)`

- `directory` can be relative (resolved against the current working directory when the object is constructed) or absolute. Create it, including any missing parent directories, if it does not exist.
- The database index is stored as JSON in `<directory>/database.json`. All state lives on disk: a new `TruchasDatabase` object opened on the same directory (in the same or a different Python process) must see every entry made earlier. An empty or brand-new directory is an empty database.
- **`TruchasDatabase.identifier(parameters)`** must be a `@staticmethod` (callable on the class and on instances). It returns the unique identifier of a parameter dictionary, defined as follows: take a copy of `parameters` and remove the key `"toolpath_file"` if it is present, then return
  `hashlib.sha1(json.dumps(copy, sort_keys=True).encode()).hexdigest()`
  (the 40-character lowercase hex SHA1 of the sorted-key JSON dump, using `json.dumps`' default separators). This means the identifier is the same in every interpreter session, does not depend on key order, and does not change when `toolpath_file` is added, removed, or changed. The caller's dictionary must not be modified. (The `toolpath_file` key is left out because the toolpath file is normally named after the identifier itself, and that name also has to be written into the input deck.)
- **`exists(parameters)`** returns `True` if an entry with this identifier is in the database, and `False` otherwise.
- **`donate(parameters, infile, dump_dir)`** takes ownership of a finished run. `infile` is the path to the input deck and `dump_dir` is the path to the Truchas output directory; relative paths are resolved against the current working directory. Both are **moved** (not copied) into the database:
  - `infile` → `<directory>/<identifier>.inp`
  - `dump_dir` → `<directory>/<identifier>_output`

  The h5 dump inside the output directory keeps its Truchas name, which comes from the original input file: `<stem of basename(infile)>.h5`. For example, if `infile` is `runs/foo-3.inp`, the dump is `<directory>/<identifier>_output/foo-3.h5`. Donating parameters that are already in the database replaces the old entry: the old output directory and input deck are overwritten, and later queries return the new run.
- **`truchas_output(parameters)`** returns a `truchas.TruchasData` opened on the database's stored h5 dump for these parameters, or `None` if there is no entry.
- **`delete(parameters)`** removes the entry from the index and deletes its stored input deck and output directory. Calling it for parameters that are not in the database does nothing and raises no error.
- **`append_new_parameters(parameters)`** migrates the database after new parameters have been added to a study. `parameters` is a dictionary of default values for the new keys. For each existing entry, the new parameter set is `parameters` updated with the entry's stored parameters, so stored values win and only missing keys take the given defaults. The entry is then re-keyed under the identifier of the new parameter set, and its files are renamed to `<new identifier>.inp` and `<new identifier>_output` (the h5 dump file name inside does not change). After migration, `exists`/`truchas_output` with the extended parameter set find the run. The old parameter set is no longer present.
- **`backup_database()`** copies `<directory>/database.json` to `<directory>/database-backup.json`.

## `TruchasStudy(tenv, tdb, nprocs)`

`tenv` is a `TruchasEnvironment` (or any object with the same `generate_input_deck(replacements, template_filename, output_filename)` and `truchas(nprocs, input_file, ...)` methods), `tdb` is a `TruchasDatabase`, and `nprocs` is the number of MPI ranks to pass to `tenv.truchas`. Template decks have fixed names: the input-deck template is `template.inp`, and the optional toolpath template is `template.json`. Both are given to `tenv.generate_input_deck` by those names. A toolpath file is generated only if `template.json` exists. Assume that the current working directory is the environment's input directory, which is where templates are found and generated decks are written.

**Parameter evaluation (common to all three methods below).** `initial_parameters` is a dict whose values are either plain values or callables. For each point `p` of the study, the working parameter dict is a copy of `initial_parameters` with `parameters[variable] = p`. Every other key whose initial value is callable is then replaced by `value(parameters)`, which evaluates the callable on the current parameter dict. Callables may depend on non-callable parameters, including the swept variable. Next, `parameters["toolpath_file"] = "<identifier>.json"` is set, where `<identifier>` is `TruchasDatabase.identifier` of the evaluated parameters. The input deck and the toolpath deck are generated from this dict, so a template can contain `{toolpath_file}`. The `initial_parameters` argument must not be modified.

- **`do_1d_parameter_study(initial_parameters, variable, points, output_metrics, output_filename)`**
  - For each point in `points`, in order: if `tdb.exists(parameters)` is false, generate an input deck from `template.inp` (any file name ending in `.inp` will do), generate the toolpath deck `<identifier>.json` from `template.json` if that template exists, run `tenv.truchas(nprocs, <input deck>)`, and `tdb.donate(...)` the input deck and the output directory of the returned output object (its `.directory` attribute). Whether or not the run was cached, the output used for the metrics is `tdb.truchas_output(parameters)`. **Truchas must not be run for parameter sets that are already in the database.**
  - `output_metrics` is a dict mapping metric names to functions `f(parameters, output)`. `output` is the `TruchasData` from the database, and the function returns a string (write it as-is; converting the return value with `str()` is fine too).
  - `output_filename` is overwritten on every call with a tab-separated table:
    - a header line: `#`, then the parameter names in `initial_parameters` insertion order, then the metric names in `output_metrics` order (for example `# x\ty\tmetric1\tmetric2`). `toolpath_file` is **not** a column.
    - one row per point, in the order of `points`. Each row has the evaluated parameter values in the same column order, formatted with `{:.3e}` (so parameter values are numeric), followed by each metric's string. `toolpath_file` is excluded.
- **`generate_1d_parameter_study_inputs(initial_parameters, variable, points)`** prepares a batch of runs, for example for a cluster array job, without running Truchas. Create the directory `parameter_study_inputs` (relative to the working directory) if needed. For each point, generate `parameter_study_inputs/<identifier>.inp` from `template.inp`, and also `parameter_study_inputs/<identifier>.json` from `template.json` if that template exists. Inside the decks, `toolpath_file` is `"<identifier>.json"` (no directory prefix). Points whose `.inp` already exists are skipped and not regenerated.
- **`register_1d_parameter_study_outputs(initial_parameters, variable, points)`** collects those runs afterwards. Truchas run on `parameter_study_inputs/<identifier>.inp` writes its output to `parameter_study_inputs/<identifier>_output/<identifier>.h5`. For each point whose `parameter_study_inputs/<identifier>.inp` exists, donate it and `parameter_study_inputs/<identifier>_output` to the database. A later `do_1d_parameter_study` over those points then reads every result from the database and runs no simulations.

## Notes

- Grading uses a hidden automated check that you cannot read. It imports the package and exercises the behaviour above with a stand-in environment object (no real Truchas run), using small real Truchas `.h5` files. Console messages and the internal layout of `database.json` are up to you.
- You have no internet access, so you cannot install packages.
