# Add a linear extrapolation option for Truchas tabular functions

Truchas tabular scalar functions (`TYPE = 'tabular'` in the `FUNCTION` input
namelist, implemented by the tabular scalar function type in
`src/truchas/functions/`) are currently evaluated outside the tabulated data
range `[x(1), x(n)]` by returning the nearest tabulated value: `y(1)` for
`x <= x(1)` and `y(n)` for `x >= x(n)`.

Add an option to use **linear extrapolation** outside the data range instead.
The current "nearest value" behaviour must stay the default.

## Required behaviour

### Evaluation

Let the table be `(x(j), y(j))`, `j = 1..n`, `n >= 2`, with strictly increasing
`x`. The evaluation variable is the component of the argument selected by the
existing `dim` setting. Inside the data range nothing changes.

- **nearest** (default): `f(x) = y(1)` for `x <= x(1)`, `f(x) = y(n)` for
  `x >= x(n)` (unchanged).
- **linear**:
  - Without smoothing (ordinary piecewise-linear interpolation), use the slope of
    the first/last data interval:
    `f(x) = y(1) + s1*(x - x(1))` for `x <= x(1)`, with `s1 = (y(2)-y(1))/(x(2)-x(1))`;
    `f(x) = y(n) + sn*(x - x(n))` for `x >= x(n)`, with `sn = (y(n)-y(n-1))/(x(n)-x(n-1))`.
  - With smoothing (`smooth=.true.`, i.e. the Akima/Hermite-cubic interpolation,
    `TABULAR_INTERP = 'akima'`), use instead the Akima tangent slope that the
    interpolation already computes at the end node: `f(x) = y(1) + t(1)*(x - x(1))`
    and `f(x) = y(n) + t(n)*(x - x(n))`. (For a two-point table this tangent is
    just the chord slope.) The extrapolated function is thus C1 at the ends.

### Antiderivative

Truchas can build the antiderivative of a (non-smoothed) tabular function
(`alloc_scalar_func_antideriv` in `scalar_func_tools`, which produces the
companion tabular antiderivative function type). The antiderivative must inherit
the extrapolation mode of the function it was built from, and must be the exact
antiderivative of the extrapolated function everywhere, i.e. `G(x0) = g0` and
`G' = f` on the whole real line:

- nearest: `G` continues linearly beyond the ends with slopes `y(1)` and `y(n)`
  (unchanged behaviour);
- linear: beyond the ends `G` gains the quadratic term from integrating the
  linear tail, e.g. for `x >= x(n)`:
  `G(x) = G(x(n)) + y(n)*(x - x(n)) + sn*(x - x(n))**2/2`, and analogously below
  `x(1)` with `s1`.

This must also hold when the normalisation point `x0` lies outside the data
range.

### Programming interface

Add an optional `character(*)` dummy argument named **`extrap`** to

- the `tabular_scalar_func` defined constructor (after the existing optional
  `dim` and `smooth` arguments), and
- both factory procedures in `scalar_func_factories`:
  `alloc_tabular_scalar_func(f, x, y, dim, smooth, extrap)` and
  `new_tabular_scalar_func(x, y, dim, smooth, extrap)`.

Accepted values are exactly `'nearest'` and `'linear'` (lower case). Absent means
`'nearest'`. Any other value is a programming error and must abort the program
(e.g. via the existing `INSIST`/assertion mechanism or a fatal error); it must
not return normally. Existing calls that omit `extrap` must keep working
unchanged.

### Input: `FUNCTION` namelist

Add a new variable **`TABULAR_EXTRAP`** (character string) to the `FUNCTION`
namelist read by `function_namelist`:

- Applies only when `TYPE = 'tabular'`. Allowed values: `'nearest'` and
  `'linear'`, matched **case-insensitively** (`'LINEAR'`, `'Linear'`, ... are
  all accepted). Default when not given: `'nearest'`.
- An unrecognised value must be a fatal input error (`TLS_fatal`, with a
  message naming `TABULAR_EXTRAP`).
- If `TABULAR_EXTRAP` is given for a non-tabular `TYPE`, it is ignored and a
  warning is issued through `TLS_warn`, consistent with the existing handling of
  the other `TABULAR_*` variables; the warning text must contain the name
  `TABULAR_EXTRAP`. The function must still be created normally.
- Like the other namelist variables, it is read on the I/O process and must be
  broadcast to all processes.
- It combines with the existing `TABULAR_INTERP` (`'linear'` / `'akima'`) and
  `TABULAR_DIM` settings.

## Constraints

- Keep the change within the existing source files of
  `src/truchas/functions/`; do not add new source files or new module
  dependencies beyond modules those files already use (plus `string_utilities`
  if you need case conversion).
- Do not change existing behaviour inside the data range or the default
  behaviour outside it.
- There is **no internet access**.
- Your work will be graded by a **hidden automated check** that you cannot
  read. It compiles the function modules and exercises the constructor, both
  factory procedures, the antiderivative, and the `FUNCTION` namelist reader,
  comparing evaluated values against the formulas above (relative tolerance
  about 1e-10), and checking the error/warning behaviour described.
