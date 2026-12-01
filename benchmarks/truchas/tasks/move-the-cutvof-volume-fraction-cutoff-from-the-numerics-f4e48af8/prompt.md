# Move CUTVOF from the NUMERICS namelist to the DIFFUSION_SOLVER namelist and delete `cutoffs_module`

The Truchas source tree is in `/workspace` (the Truchas checkout itself; look for the top-level `CMakeLists.txt` and `src/truchas/`).

## Background

The `CUTVOF` volume-fraction cutoff is currently an input variable of the `NUMERICS` namelist. Its value is stored in `cutoffs_module` (`src/truchas/setup/scalars/cutoffs_module.F90`). It is the last variable left in that module, and only the diffusion (heat transfer) solver uses it, when it culls material fragments: with flow and void enabled, the heat transfer solver removes all material from any cell whose non-void volume fraction is below this threshold.

Move the variable into the diffusion solver and read it from the diffusion solver's namelist. Then delete `cutoffs_module`.

## Requirements

1. **New input location.** `CUTVOF` becomes a variable of the `DIFFUSION_SOLVER` namelist (real, dimensionless).
   - If it is not given, the default is `1.0e-8`. This is the same value the old NUMERICS default produced.
   - A value `<= 0` is a fatal input error: Truchas must stop with an error and a non-zero exit status. Positive values below 1 (for example `1.0e-3` or `0.3`) must be accepted.
   - The value given in `DIFFUSION_SOLVER` must be the threshold that the material-fragment culling step actually uses. That step applies to the transient-void heat transfer solver (flow + void, `stepping_method = 'Non-adaptive BDF1'`). A larger `CUTVOF` must visibly change the computed temperatures.
   - The value has to reach the diffusion solver correctly in parallel runs too, i.e. it must be broadcast like the other namelist inputs.
2. **Remove it from NUMERICS.** `CUTVOF` is no longer a `NUMERICS` namelist variable. A deck that sets `cutvof` in `&NUMERICS` must fail to read, like any other unknown namelist variable (fatal error, non-zero exit). Remove its NUMERICS defaulting, validation and broadcast too.
3. **Delete `cutoffs_module`.** Remove `src/truchas/setup/scalars/cutoffs_module.F90` and any build-system references to it or its directory, so that no `cutoffs_module` is defined anywhere in the tree. Truchas must still configure and build.
4. **Update the test deck.** `test/sloshing-flow/sloshing-flow.inp` currently sets `cutvof = 1.0e-8` in `&NUMERICS`. Move that setting into its `&DIFFUSION_SOLVER` namelist.
5. **Physics unchanged.** With `CUTVOF = 1.0e-8`, whether given explicitly in `DIFFUSION_SOLVER` or left to the default, the sloshing-flow problem must reproduce its stored golden output (`test/sloshing-flow/sloshing-flow_golden/sloshing-flow.h5`) within that test's existing tolerances (same cycle count, `Z_TEMP` max relative error ≤ 1e-10, fluid `VOF` max absolute error ≤ 1e-8).
6. Optionally, update the reference-manual pages for the NUMERICS and DIFFUSION_SOLVER namelists under `doc/reference-manual/`. This is not graded.

## Environment notes

- **There is no internet access.**
- **A hidden check that you cannot read grades your work.** It builds the Truchas executable from your tree and runs the sloshing-flow problem in **serial (1 MPI rank)** several times: with `CUTVOF` set explicitly in `DIFFUSION_SOLVER`, with it omitted, with a large value, with your updated `sloshing-flow.inp`, with `cutvof` in `NUMERICS`, and with a negative value. It checks the success/failure behaviour and numeric results described above.
- Build commands: `/opt/truchas-tools/configure-truchas.sh Release`, then `/opt/truchas-tools/build-truchas.sh` (add `--target truchas_exe` to build only the executable). Tests: `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
- The third-party libraries installed in this container are newer than this Truchas snapshot. As a result, the unmodified tree has a few compile/runtime incompatibilities that have nothing to do with this task:
  - `parameter_list` `%name()` / `%set_name()` were renamed `%path()` / `%set_path()` in petaca, and `params%get` needs `default=` as a keyword argument.
  - Newer hypre requires `HYPRE_Initialize()` before creating IJ objects.
  - Multi-rank runs may crash during mesh partitioning.

  The grader applies its own compatibility shims for these. Do not treat them as part of the task. You may patch them locally to build and test, and run problems serially, e.g. `mpiexec -n 1 <build>/src/truchas/t-linux.x86_64.gnu -o:outdir deck.inp`.
