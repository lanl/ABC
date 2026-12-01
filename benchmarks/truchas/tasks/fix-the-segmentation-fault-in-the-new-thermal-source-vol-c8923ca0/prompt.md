# Fix the crash in THERMAL_SOURCE cell-set volumetric heat sources (Truchas issue #594)

## Background

Truchas has two input namelists for external volumetric heat sources (power per
unit volume) in the heat-transfer model:

- the old, deprecated `DS_SOURCE` namelist (`equation = 'temperature'`,
  `cell_set_ids`, `source_constant` / `source_function`), and
- the newer `THERMAL_SOURCE` namelist (documented in
  `doc/reference-manual/THERMAL_SOURCE_Namelist/index.rst`). Its cell-set form
  is: `name` (required, unique), `cell_set_ids`, and exactly one of `source`
  (a real constant) or `source_func` (the name of a `FUNCTION` namelist). The
  function is evaluated as `f(t, x, y, z, T)`: time, the cell-centroid
  coordinates, and the cell temperature, in that order.

  The source is q(t,x) = f(t,x,T) on the union of the listed cell sets and 0
  elsewhere; several `THERMAL_SOURCE` namelists with disjoint cell sets are
  summed.

Every simulation that uses the `THERMAL_SOURCE` **cell-set** form (`cell_set_ids`
with `source` or `source_func`) currently dies with a segmentation fault (signal
11) when the heat-transfer model is set up or first evaluated. This applies to
constant and function-valued sources alike.

## What you must do

1. **Fix the code** so that `THERMAL_SOURCE` cell-set sources work correctly:
   - No crash, and no out-of-bounds or unallocated-array access. The hidden
     check builds Truchas in **Debug** mode (`configure-truchas.sh Debug`, which
     uses gfortran `-fcheck=bounds,do,mem,pointer`). Any runtime bounds or
     allocation error counts as a failure.
   - The computed source field must be physically correct. That means the
     value is `source` (or `f(t,x,y,z,T)` at the cell centroid and the current
     cell temperature) in cells of the listed sets, **0 in every other cell**,
     and the sum of the contributions where several namelists are given.
     Temperature-dependent functions (non-zero exponent on the 5th variable, T)
     must get the actual cell temperature.
   - Constant (`source`) and function (`source_func`) forms must both work, on
     their own or mixed in one input file.
2. **Migrate the regression-test input decks** that still use `DS_SOURCE` to the
   equivalent `THERMAL_SOURCE` form. These are `test/ds6/ds6.inp`,
   `test/ds7/ds7.inp`, `test/ds9/ds9.inp`, `test/sloshing-flow/sloshing-flow.inp`,
   `test/vfrad1/vfrad1.inp`, `test/vfrad1-tet/vfrad1-tet.inp` and
   `test/vfrad1-patch/vfrad1-patch.inp`. For each one, replace the `DS_SOURCE` block
   with a `THERMAL_SOURCE` block that has a unique `name`, the same
   `cell_set_ids`, and `source = <constant>` or `source_func = '<function>'`.
   Do not change the physics.

Do not change `THERMAL_SOURCE` input syntax or semantics, and do not route these
decks back through `DS_SOURCE`. The fix belongs in the code path that the
`THERMAL_SOURCE` namelist feeds.

## How the result is graded

A hidden check that you cannot read grades your work. It builds your tree in
Debug mode with the provided tooling. It then uses `THERMAL_SOURCE` versions of
the seven decks above and runs these existing regression tests, which must all
pass against their stored reference/analytic data:

`ds6`, `ds7`, `ds9`, `sloshing-flow`, `vfrad1`, `vfrad1-tet`, `vfrad1-patch`

It also runs an extra variant of `ds9`. The mesh, boundary conditions and
material are the same, and the run continues to t = 40. Both cell sets use
`source_func` with temperature-dependent polynomial sources that are equal to 1
at the exact steady solution T* = 9 + 6xy − x² − y²:

- set 1: f = 19 + 12xy − 2x² − 2y² − 2T
- set 2: f = 10 + 6xy − x² − y² − T

The final temperature must match T* to a maximum relative error of 2e-3.

## Building and testing

```
/opt/truchas-tools/configure-truchas.sh Debug     # or Release
/opt/truchas-tools/build-truchas.sh
/opt/truchas-tools/test-truchas.sh -R '^(ds6|ds7|ds9|sloshing-flow|vfrad1|vfrad1-tet|vfrad1-patch)$'
```

`TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR` and `TRUCHAS_INSTALL_DIR` control where
the tools look. Always configure before building. If a build directory gets into
a strange state after big source changes, use a fresh one.

## Constraints

- You have no internet access. All third-party libraries are prebuilt in
  `/opt/truchas-tpl`.
- A hidden check that you cannot read grades the result.
