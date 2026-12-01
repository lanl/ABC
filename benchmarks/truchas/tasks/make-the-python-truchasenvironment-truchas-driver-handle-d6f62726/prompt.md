# Fix Python absolute path errors in `TruchasEnvironment.truchas()`

The Truchas Python package (`src/python/truchas/`) provides `TruchasEnvironment`, whose
`truchas(nprocs, input_file, restart_file=None, output_dir=None, overwrite_output=None)`
method launches a Truchas run (via `mpiexec -n <nprocs> <truchas executable> ...`) and
returns `(terminal_output, TruchasData)` where the `TruchasData` object is opened on the
run's HDF5 output file.

An environment has an **input directory** and a **working directory** (the constructor
arguments `input_dir` and `working_dir`). The method currently breaks when callers pass
absolute paths, or relative paths containing directory components. Fix it so that:

1. **`input_file`** — if it is an absolute path, it is used as-is; otherwise it is
   interpreted relative to the environment's input directory (current behaviour).
   The file Truchas is run on must be that file.
2. **`restart_file`** (optional) — if absolute, used as-is; otherwise relative to the
   input directory (current behaviour). It is passed to Truchas with `-r:<path>`.
3. **`output_dir`** (optional) — if absolute, used as-is; otherwise relative to the
   working directory (current behaviour). It is passed to Truchas with `-o:<path>`.
4. **Output naming uses only the input file's basename.** Let `name` be the input
   file's basename without its extension (e.g. `/a/b/cast.inp` or `sub/cast.inp` →
   `cast`). When `output_dir` is not given, the output directory is
   `<working directory>/<name>_output` — no leading directory components from
   `input_file` may leak into it. In all cases the returned `TruchasData` must be
   opened on `<output directory>/<name>.h5`, which is where Truchas writes its output
   (Truchas names the `.h5` file after the input file's basename inside the output
   directory).

Examples (input dir `I`, working dir `W`):

| call | Truchas runs | returned data file |
|---|---|---|
| `truchas(1, "c.inp")` | `I/c.inp` | `W/c_output/c.h5` |
| `truchas(1, "sub/c.inp")` | `I/sub/c.inp` | `W/c_output/c.h5` |
| `truchas(1, "/abs/c.inp")` | `/abs/c.inp` | `W/c_output/c.h5` |
| `truchas(1, "c.inp", output_dir="o")` | `I/c.inp` | `W/o/c.h5` |
| `truchas(1, "/abs/c.inp", output_dir="/out")` | `/abs/c.inp` | `/out/c.h5` |
| `truchas(1, "c.inp", restart_file="/r/c.restart")` | `I/c.inp`, restart `/r/c.restart` | `W/c_output/c.h5` |

Keep all existing relative-path behaviour, the public API (`TruchasEnvironment`
constructor signature and the `truchas()` signature/return value), and the Truchas
command-line conventions (`-o:`, `-r:`, `-f`, input file as final argument) unchanged.

## Constraints

- No internet access.
- Your solution will be graded by a hidden check you cannot read. It exercises
  `truchas()` with relative, nested-relative and absolute paths for the input file,
  restart file and output directory, and checks which files Truchas is invoked on and
  which `.h5` file the returned data object refers to.
