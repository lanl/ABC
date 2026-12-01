# Restore a numerical parameter to the time-domain Joule heat solver

## Background

Truchas computes induction-heating Joule heat with a time-domain Maxwell solver
(the `ELECTROMAGNETICS` namelist configures it). The legacy solver had a numerical
parameter, `num_etasq`, that was dropped when the time-domain Joule heat solver was
overhauled. Your job is to add it back in a somewhat altered form: as a
**reduction factor for the speed of light** in non-conducting regions.

In the quasi-magnetostatic regime, Maxwell's equations can become very
ill-conditioned and difficult to solve in regions with zero electrical
conductivity, such as free space. Artificially reducing the speed of light in
those regions helps with that. The reduction factor is called `r` here.

## Required behaviour

1. **New namelist variable.** Add a real variable `C_RATIO` to the
   `ELECTROMAGNETICS` namelist. Like all namelist input it is case-insensitive, so
   input decks may write it as `c_ratio`.
   - Type: real
   - Default: 1, meaning no reduction. When `C_RATIO` is absent from the input,
     the solver must behave exactly as it does now. The computed Joule heat must be
     unchanged.
   - Valid values: `0 < C_RATIO <= 1`. A value `<= 0` or `> 1` is a fatal input
     error: Truchas must stop with an error and a non-zero exit status rather
     than continue. The wording of the error message is up to you.
   - It must work in parallel runs, just like the other `ELECTROMAGNETICS`
     variables.

2. **Effect on the solver.** When `C_RATIO = r` is given, the time-domain Joule
   heat solver must replace the permittivity with

   &nbsp;&nbsp;&nbsp;&nbsp;`epsilon -> epsilon / r**2`

   **only in cells where the electrical conductivity is exactly zero.** Leave the
   permittivity of every cell with non-zero conductivity unchanged. Leave the
   conductivity and permeability unchanged everywhere. This only changes the
   displacement-current term `d(epsilon E)/dt`, which in the magnetostatic regime
   is a very small perturbation. Here `epsilon` is the full cell permittivity the
   solver normally uses: `epsilon_0 * (1 + chi_e)`, where `chi_e` is the
   material's `electric_susceptibility`.

   Consequence: for a given problem, a run with `C_RATIO = r` must give the same
   Joule heat (to round-off) as a run with no `C_RATIO` where each
   zero-conductivity material's `electric_susceptibility` `chi` is replaced by
   `(1 + chi)/r**2 - 1`.

3. **Documentation.** Add an entry for `c_ratio` to the ELECTROMAGNETICS namelist
   reference manual page (`doc/reference-manual/ELECTROMAGNETICS_Namelist/index.rst`).
   Give its meaning, type, default, valid range and the `epsilon -> epsilon/r**2`
   note. For typical induction-heating problems, values like `1e-3` or `1e-4`
   have no significant effect on the computed Joule heat. In general the
   requirement is `omega*epsilon/r**2 << sigma`, where `omega` is the driving
   frequency.

4. Do not break existing behaviour. The existing electromagnetics regression
   tests (e.g. `em1`, `em2`, `em3`) must keep passing. You may use the new
   variable in the `em3` test input (`test/em3/em3.inp`), e.g. `c_ratio = 1e-3`,
   if you wish.

## Building and testing

The environment is already set up (`TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`,
`TRUCHAS_INSTALL_DIR`, `TRUCHAS_TPL_DIR`):

- Configure: `/opt/truchas-tools/configure-truchas.sh Release`
- Build: `/opt/truchas-tools/build-truchas.sh`
- Run tests: `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (forwards to ctest;
  `-N` lists tests)

Always configure before building. A full build takes about 10 seconds.

## Constraints and grading

- There is **no internet access**. Do not try to download or install anything.
- A **hidden check that you cannot read** grades your work. It builds your tree
  and runs small induction-heating problems that include non-conducting regions,
  with and without `C_RATIO`. It checks the Joule heat against the requirements
  above, including the default no-op behaviour and the rejection of invalid
  values, and it runs the existing EM regression tests.
