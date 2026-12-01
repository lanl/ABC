# Add an optional general-replacement function to `TruchasStudy`

`TruchasStudy` (Python, `src/python/truchas/TruchasStudy.py`) drives 1-D parameter
studies. It takes a Truchas environment (`tenv`, which provides
`generate_input_deck(params, template, outfile)` and `truchas(nprocs, input_file)`)
and a `TruchasDatabase` (`tdb`, which provides `exists(params)`,
`donate(params, input_file, output_dir)` and `truchas_output(params)`). Right now
the dictionary used to fill the templates is exactly the study's parameter
dictionary. Users need a way to derive a completely different set of template
replacements from the study parameters, plus a hook to write extra per-run output.

## Required changes

### New optional keyword arguments

- `do_1d_parameter_study(self, initial_parameters, variable, points, output_metrics, output_filename, replacement_parameters=None, extra_outputs=None)`
- `generate_1d_parameter_study_inputs(self, initial_parameters, variable, points, replacement_parameters=None)`
- `register_1d_parameter_study_outputs(self, initial_parameters, variable, points, replacement_parameters=None)`

`replacement_parameters`: a function of one argument (the evaluated parameter
dictionary at a given point of the study) that returns a **completely new**
dictionary of template replacements. If it is `None`, the replacements are just a
copy of the evaluated parameter dictionary.

`extra_outputs` (only for `do_1d_parameter_study`): a function of four positional
arguments `(parameters, output, output_filename, i)` — the evaluated
(pre-replacement) parameter dictionary, the Truchas output object obtained from
`tdb.truchas_output(...)` for that point, the study's `output_filename` exactly as
passed in, and the 0-based iteration index into `points`. It is called once per
point, **after** that point's line has been appended to the output table file. If
`None`, nothing extra happens.

### Per-point semantics (all three methods)

For each point `p`:

1. Start from a fresh copy of `initial_parameters` (nothing carries over from the
   previous point), set `parameters[variable] = p`.
2. Evaluate every callable value `f` in that dict as `f(dict)` (functions of the
   other, non-function parameters), giving the evaluated `parameters`.
3. Build `replacements` from `parameters` (via `replacement_parameters` if given).
4. Compute `identifier = TruchasDatabase.identifier(replacements)` (this hash
   already ignores the `toolpath_file` key) and set
   `replacements["toolpath_file"] = f"{identifier}.json"`.

Then **the replacements dictionary (not the raw parameters) is what is used
everywhere** templates or the database are involved:

- every `tenv.generate_input_deck(...)` call (both `template.inp`, and
  `template.json` when that file exists in the current directory),
- `tdb.exists(...)`, `tdb.donate(...)`, and `tdb.truchas_output(...)`.

File naming is identifier-based, using that same identifier:

- `do_1d_parameter_study`: the generated input deck is `"{identifier}.inp"` and the
  toolpath file `"{identifier}.json"` in the current working directory (this replaces
  the old `<study-basename>-<i>.inp` naming). Truchas is run on that input deck and
  it is donated together with the run's `output.directory`, as before. If
  `tdb.exists(replacements)` is true, nothing is generated, run, or donated.
- `generate_1d_parameter_study_inputs` and `register_1d_parameter_study_outputs`:
  keep using `parameter_study_inputs/{identifier}.inp`, `.json`, and
  `{identifier}_output`, with the identifier now computed from the replacements.
  Existing behaviour is otherwise unchanged (generation skipped when the `.inp`
  already exists; registration only for `.inp` files that exist).

What still uses the **pre-replacement** evaluated `parameters`:

- The output table: header (`# ` + tab-joined `initial_parameters` keys then
  `output_metrics` keys) and per-point rows (parameter values formatted `.3e`,
  excluding `toolpath_file`, followed by the metric strings) keep their current
  format.
- The `output_metrics` functions are called as `f(parameters, output)`.
- `extra_outputs` receives `parameters`.

Without any callbacks, behaviour must be the same as with an identity
replacement function.

## Constraints

- No internet access.
- Your work is graded by a hidden automated check that you cannot read. It
  exercises these methods with stub `tenv`/`tdb` objects (no Truchas build or run
  needed).
