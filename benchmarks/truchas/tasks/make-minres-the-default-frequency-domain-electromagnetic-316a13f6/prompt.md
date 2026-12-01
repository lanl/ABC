# Make `minres` the default frequency-domain EM solver

Truchas solves the frequency-domain Maxwell equations (used for microwave heating, and for induction heating when it uses the FD solver) with a solver configured from the `FDME_SOLVER` input namelist. The namelist has a `SOLVER_TYPE` character variable. Its valid values are `'minres'` (preconditioned CS-MINRES, an iterative solver) and `'mumps'` (a direct solver, available only in builds compiled with MUMPS).

Right now `SOLVER_TYPE` is required. If an input deck leaves it out of `FDME_SOLVER`, the run stops with a fatal "SOLVER_TYPE not specified" error.

## Required change

Make `'minres'` the default for the FD solver:

1. **Input namelist.** If `SOLVER_TYPE` is left out of the `FDME_SOLVER` namelist, the run must go ahead as if `SOLVER_TYPE = 'minres'` had been given. All the minres options in the same namelist (`rel_tol`, `max_iter`, `print_level`, `precon_type`, `pc_damping`, the `ssor_*` and `boomer_*` options, and so on) must still be read and applied as they are for an explicit `'minres'`. A deck that leaves out `SOLVER_TYPE` must give the same electric field as the same deck with `SOLVER_TYPE = 'minres'`.
2. **Solver object.** The frequency-domain solver type `fdme_solver` (module `fdme_solver_type`) is initialized by its `init(mesh, params, stat, errmsg)` method, which reads the `"solver-type"` string parameter from the parameter list it is given. If that parameter list has no `"solver-type"` entry, `init` must use `"minres"` and succeed (`stat == 0`). It must not return an error. This applies when `init` is called directly with a hand-built parameter list, not only when the list comes from the input namelist.

## Behaviour that must not change

- `SOLVER_TYPE = 'minres'` given explicitly works exactly as it does now.
- An invalid `SOLVER_TYPE` value in the namelist (anything other than `'minres'` or `'mumps'`) must still be a fatal input error, and the run must not complete.
- `SOLVER_TYPE = 'mumps'` in a build without MUMPS support must still be a fatal error.
- An invalid `"solver-type"` value passed directly to `fdme_solver%init` must still make it return a non-zero `stat`.
- Leave all other `FDME_SOLVER` requirements alone. For example, `PRECON_TYPE` is still required when the solver is minres.

## How it will be checked

A hidden check you cannot read will grade your work. It builds the tree with the standard configure/build scripts. It then runs the existing waveguide problem `test/waveguide/wg1.inp` with every `solver_type` line removed, and also with `solver_type = 'minres'` given explicitly. The two runs must both finish normally and produce the same `|E|` field. That field must still agree with the analytic waveguide solution, as in the existing `wg1` test. The check also confirms that an invalid value and `'mumps'` are still rejected. Finally, it calls `fdme_solver%init` directly on a small mesh with a parameter list that has no `"solver-type"` entry and expects success. It also calls it with an invalid `"solver-type"` and expects failure.

## Constraints

- You have no internet access.
- Build and test commands: `/opt/truchas-tools/configure-truchas.sh Release`, `/opt/truchas-tools/build-truchas.sh`, `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (for example, `-R wg1`).
