# Truchas: accept `'velocity'` and `'pressure'` as user-facing FLOW_BC conditions

## Background

The Truchas source tree is in the current working directory (`/workspace`). Fluid-flow boundary conditions are given in the input deck with `FLOW_BC` namelists. Each one has `NAME` (unique), `FACE_SET_IDS`, `CONDITION`, and either `DATA_CONSTANT` (up to 3 reals) or `DATA_FUNCTION` (the name of a user-defined function). The `CONDITION` values accepted today are `'velocity dirichlet'`, `'pressure dirichlet'`, `'pressure neumann'`, `'slip'`, `'no slip'` and `'surface tension'`. They are matched case-insensitively. Any other value is a fatal input error (`unknown CONDITION`).

These are the low-level conditions the flow solver works with. Some of them cannot be used alone. For example, a velocity inlet has to be written as two namelists on the same face sets:

```
&FLOW_BC
  name = 'inflow'
  face_set_ids = 1
  condition = 'velocity dirichlet'
  data_constant = 4.0, 0.0, 0.0
/
&FLOW_BC
  name = 'inflow-p'
  face_set_ids = 1
  condition = 'pressure neumann'
/
```

## Task (commit subject: "Offer 'velocity' and 'pressure' BCs as user input")

Add two new user-level `CONDITION` values. Each one installs the complete set of underlying flow BCs from a single `FLOW_BC` namelist:

- **`condition = 'velocity'`** means prescribed velocity, i.e. velocity Dirichlet plus homogeneous pressure Neumann on the same face sets.
  - Its data is a velocity 3-vector, given exactly like `'velocity dirichlet'`: either `DATA_CONSTANT` with all three components, or `DATA_FUNCTION` naming a vector function.
  - The pressure-Neumann part has no user data. Its value is 0.
- **`condition = 'pressure'`** means prescribed pressure, i.e. pressure Dirichlet with the usual velocity-Neumann treatment, given exactly like `'pressure dirichlet'`.
  - Its data is a scalar: `DATA_CONSTANT` with exactly one value, or `DATA_FUNCTION`.
  - It must take part in everything a `'pressure dirichlet'` boundary takes part in. In particular this covers the pressure-increment (dp) Dirichlet data used by the projection step. Without that, a nonzero boundary pressure is not handled correctly.

### Required behaviour

1. **Exact equivalence.** A deck that uses the composite form must give the same solution as the equivalent deck that uses the existing explicit form. That is:
   - one `'velocity'` namelist ≡ a `'velocity dirichlet'` namelist plus a `'pressure neumann'` namelist on the same face sets;
   - one `'pressure'` namelist ≡ one `'pressure dirichlet'` namelist.

   "The same solution" means identical velocity and pressure fields at every output time, to round-off. The explicit forms must keep working unchanged.
2. **Mixing.** Composite and explicit conditions can be combined freely in one deck, for example a `'velocity'` inlet with a `'pressure dirichlet'` outlet, or a `'velocity dirichlet'` + `'pressure neumann'` inlet with a `'pressure'` outlet.
3. **Case-insensitive** matching, like the existing values (`'Velocity'` and `'PRESSURE'` must work).
4. **Input validation.** The new values must be validated the same way as their explicit counterparts. Each of these is a fatal input error, with a non-zero exit status and no simulation run:
   - `'velocity'` with `DATA_CONSTANT` that does not give all 3 components (for example only `4.0`);
   - `'pressure'` with `DATA_CONSTANT` that is not a single scalar (for example `1.0, 2.0, 3.0`);
   - either new condition with neither `DATA_CONSTANT` nor `DATA_FUNCTION`.

   The wording of the messages is up to you.
5. **Robustness.** The parameters stored for a `'velocity'` boundary hold 3-vector data. When the BC setup consults that same boundary for its homogeneous pressure-Neumann part, it must not crash or abort on the vector-valued data. It must simply use the zero default for that scalar condition.
6. **Parallel runs** must give the same results as serial runs (to round-off).
7. Update `test/steady-flow/steady-flow-1a.inp` to use the new single-namelist forms: a `'velocity'` inlet (face set 1, `4.0, 0.0, 0.0`) and a `'pressure'` outlet (face set 2, `0.0`).

### How it will be checked

A hidden check that you cannot read builds your tree and runs short simulations of the `test/steady-flow/steady-flow-1a` problem. It uses the mesh `mesh1a.gen` with the same `OUTPUTS`, `FLOW`, `NUMERICS`, `BODY`, `MATERIAL`/`PHASE` setup, and the `'slip'` walls on face sets 3, 4 and 5. Only the inlet/outlet `FLOW_BC` namelists vary, along with the initial body velocity in some runs. Examples:

- `'velocity'` inlet `4.0, 0.0, 0.0` on face set 1 and `'pressure'` outlet `0.0` on face set 2. The final (t = 2.0) cell velocity `Z_VC` must be (4, 0, 0) and the pressure `Z_P` must be 0, both to within 1e-9.
- Outlet pressure `5.0` with zero initial velocity in the `BODY` namelists. The final velocity must be (4, 0, 0) and the pressure must be 5.0 everywhere, to within 1e-9. The composite form must also match the explicit form at every output time, to within 1e-9.
- Mixed composite/explicit decks, case variants, a 4-rank run, and each of the invalid-data cases listed above (these must terminate with a non-zero status).

Fields are read from the `.h5` output file.

## Environment notes

- There is **no internet access**.
- `/opt/truchas-tools/configure-truchas.sh` expects a newer source layout and cannot configure this revision directly. Use the provided helper instead. It copies a tree to a scratch directory, applies build-compatibility tweaks to the copy only, then configures and builds the executable and prints its path:
  ```
  /tmp/truchas-compat/build-scratch.sh /workspace /tmp/truchas-scratch
  ```
  Rebuilds after an edit are incremental and take a few seconds. Do not rely on any edits to the build system. The grader applies its own compatibility tweaks to a fresh copy of your tree.
- To run a deck, put the deck and `mesh1a.gen` in one directory, then run from that directory:
  ```
  mpirun --oversubscribe -np 1 <exe> deck.inp
  ```
  Output goes to `deck_output/deck.h5`. Fields are under `Simulations/MAIN/Series Data/Series N/{Z_VC,Z_P}`, and the time is in the `time` attribute. `python3` with `h5py`/`numpy` is available.
- The Python regression drivers under `test/` (for example `test1a.py`) are Python 2 and are not runnable here. Do not rely on ctest for this change.
