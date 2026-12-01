# Truchas: replace the BODY "temperature gradient" keywords with a FUNCTION reference

The Truchas source tree is at `/workspace/truchas`. It is a late-2015 snapshot of the code.

## Background

The `BODY` namelist sets the initial state of each material body. Right now a body's
initial temperature is given in one of two ways:

* a constant, `TEMPERATURE = <real>`, or
* an ad-hoc cylindrical "temperature gradient". `TEMPERATURE` gives the reference value
  T0, and a group of extra keywords sets the gradient: `TG_ORIGIN`, `TG_AXIS`,
  `TG_Z_CONSTANTS`, `TG_Z_EXPONENTS`, `TG_Z_BOUNDS`, `TG_R_CONSTANTS`, `TG_R_EXPONENTS`
  and `TG_R_BOUNDS`. The field is `T = T0*(P(dz) + P(dr))`. The implementation is in a
  dedicated module, `tempGrad_module`, under `src/truchas/setup/base_types/`.

Truchas already has a general `FUNCTION` namelist (types `'polynomial'`,
`'smooth step'`, `'library'`). It defines named scalar functions of the position
`(x, y, z)`. The goal is to use that facility for spatially varying initial
temperatures and to retire the special-purpose gradient code. In the author's words:
*"BODY namelist 'temperature gradient' specification replaced with a FUNCTION namelist
reference."*

## Requirements

1. **New BODY keyword `TEMPERATURE_FUNCTION`** (character string, up to 31 characters).
   Its value is the `NAME` of a `FUNCTION` namelist in the same input file. Treat the
   function as a function of cell position `(x, y, z)`. A body's initial temperature in
   each cell is the function evaluated at that cell's **centroid**. A `FUNCTION`
   namelist may appear anywhere in the input file, before or after the `BODY` that
   refers to it.

2. **Exactly one of `TEMPERATURE` or `TEMPERATURE_FUNCTION`** must be given in each
   `BODY` namelist.
   * `TEMPERATURE = c` alone gives the same uniform initial temperature `c` as now.
   * Giving **both** keywords, or **neither**, is a fatal input error.
   * A `TEMPERATURE_FUNCTION` that names no `FUNCTION` namelist is a fatal input error.

   "Fatal input error" means Truchas stops during input processing with a non-zero exit
   status. It must not go on to run the simulation. The wording of the error message is
   up to you.

3. **Initialization uses the function.** When the initial state is built from the
   bodies, every cell a body touches gets the cell-centroid temperature from that body's
   function. That covers both the cell temperature and the enthalpy accumulated from the
   body, which must be the material's enthalpy density at that temperature, as is done
   now for constant temperatures. For a single-material, constant-property, non-void
   cell, the output initial `Z_TEMP` must equal f(centroid). The initial `Z_ENTHALPY`
   must equal what the unmodified code already writes for that cell when the body has a
   constant `TEMPERATURE` equal to f(centroid). In other words, keep Truchas's existing
   enthalpy-density computation, evaluated at the cell's own temperature.

4. **Parallel correctness.** The new keyword must reach every process, just as the other
   BODY values do today. A parallel build must behave like a serial one. The grading
   build is serial.

5. **Remove the old mechanism completely.** Delete `tempGrad_module` from the source
   tree and from the CMake source lists, and remove every `TG_*` keyword from the `BODY`
   namelist. An input deck that still uses a `TG_*` keyword in a `BODY` namelist must
   now fail input processing with a non-zero exit status, as any unknown namelist
   variable would.

6. **Port the affected regression decks.** These input files use `TG_*` keywords today:

   * `test/gap-rad/gap-rad.inp`
   * `test/gap-rad-flow/gap-rad-flow.inp`
   * `test/htvoid1/htvoid1.inp`
   * `test/htvoid2/htvoid2.inp`
   * `test/htvoid4/htvoid4.inp`

   Rewrite each one to use `TEMPERATURE_FUNCTION` plus `FUNCTION` namelists (polynomials
   are the natural choice). Each must give **the same initial temperature field as the
   original gradient form**. Use the exact semantics of the existing gradient code:
   * default values of the gradient keywords
   * the default origin and axis
   * the constant term of P(dz)
   * the fact that `dr` is a distance, so `r = |x|` when the axis lies along a coordinate
     direction and the mesh straddles the axis
   * any clipping

   Do **not** change these decks' other physics settings, meshes, output times, probes,
   or the stored reference data (`*_golden`, `*_pgolden` directories, and the
   reference values in the `test*.py` scripts). Those references must remain valid
   for the ported decks.

## How the result is graded

A hidden check you cannot read grades your work. It builds your tree as a serial
Release executable and then does the following:

* **Runs the five ported decks** from your tree's `test/` directories, serially.
  For each deck it compares the cell `Z_TEMP` field in the HDF5 output with the
  original (pre-change) behaviour:
  * the initial (cycle-0) output, over all non-void cells, to within an absolute
    1e-6;
  * the final output, to within an absolute 1e-6;
  * the final cycle number, which must be identical;
  * the final time.
* **Runs small hidden decks of its own.** These use `TEMPERATURE_FUNCTION` with
  multi-variable polynomial `FUNCTION`s (including `POLY_REFVARS`), function names
  with spaces and hyphens, a `FUNCTION` namelist placed after the `BODY` that uses it,
  a constant-`TEMPERATURE` body, and a two-body mesh mixing a function-defined body
  with a constant body. The check compares the cycle-0 `Z_TEMP` and `Z_ENTHALPY` with
  the analytic values from requirement 3, to within about 1e-9.
* **Runs decks that must be rejected**, each of which must exit non-zero:
  * both `TEMPERATURE` and `TEMPERATURE_FUNCTION` given;
  * neither given;
  * an unknown function name;
  * a leftover `TG_*` keyword.

## Building and running in this environment

The stock helpers in `/opt/truchas-tools/` (`configure-truchas.sh` and the related
scripts) do **not** work for this 2015-era tree. The tree has no
`config/linux-gcc.cmake`, its Python/ctest harness is Python 2, and some bundled
sources need minor modern-compiler workarounds. Use this helper instead:

```
build-truchas-legacy [SRC_TREE] [WORK_DIR]     # defaults: /workspace/truchas, /tmp/truchas-legacy
```

It copies the source tree to `WORK_DIR/src` and applies a few compiler-compatibility
patches **to the copy only**. Those patches touch the bundled PGSLib
`pgslib_type_module.F`, `distributed_mesh/mesh_manager.F90`, and the
NetCDF/HYPRE external-project build scripts. You do not need to change those files.
The helper then builds a serial executable in `WORK_DIR/build` and prints its path.
The first build takes about a minute; rebuilds are incremental. The grading build uses
the same recipe.

Run a deck from its directory with `<executable> deck.inp`. Output goes to
`deck_output/deck.h5`; Python 3 with `numpy` and `h5py` is available for inspecting
it. Fields are under `Simulations/MAIN/Series Data/Series N/`, for example `Z_TEMP`,
`Z_ENTHALPY` and `CENTROID`. The ctest/Python test drivers are not usable here.
Comparing your runs against the `*_golden` HDF5 files, or against a build of the
unmodified tree, is a good way to check your deck conversions.

## Constraints

* There is no internet access.
* Change only what the task needs, and keep the existing code conventions.
