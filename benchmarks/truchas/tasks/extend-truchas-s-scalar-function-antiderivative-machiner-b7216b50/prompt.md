# Allow tabular functions for specific heat (issue 285)

Truchas computes each phase's `"enthalpy"` property by integrating its
`"specific heat"` property in temperature (see `material_utilities`, which calls
`ALLOC_SCALAR_FUNC_ANTIDERIV` from `scalar_func_tools` and then
`ALLOC_SCALAR_FUNC_PRODUCT` to multiply by a constant density). Today that only
works when the specific heat is a constant or a single-variable polynomial. If a
user defines the specific heat with a `&FUNCTION` namelist of `type = 'tabular'`,
`ALLOC_SCALAR_FUNC_ANTIDERIV` returns a non-zero `stat` ("cannot create
antiderivative for this type of function") and the run aborts with
`unable to integrate the "specific heat" property`.

Make tabular specific-heat functions work. The code lives in
`src/truchas/functions/` (the scalar-function classes, `scalar_func_factories`,
`scalar_func_tools`, and `function_namelist`).

## Requirements

### 1. Antiderivative of a tabular function

A `TABULAR_SCALAR_FUNC` (built from strictly increasing nodes
`x(1) < ... < x(n)`, `n >= 2`, values `y(1..n)`, and a variable index `dim`,
default 1) evaluates, at the component `s = x_vec(dim)` of its argument, to:

- linear interpolation between the bracketing nodes for `x(1) < s < x(n)`;
- the constant `y(1)` for `s <= x(1)` and the constant `y(n)` for `s >= x(n)`.

`CALL ALLOC_SCALAR_FUNC_ANTIDERIV (F, X0, G0, G, STAT, ERRMSG)` must now accept
an `F` whose dynamic type is `TABULAR_SCALAR_FUNC`, return `STAT == 0`, and
allocate `G` (a `class(scalar_func)`) as the **exact** antiderivative of `F` with
`G%EVAL([X0]) == G0`, i.e.

    G(s) = G0 + integral from X0 to s of F(t) dt

for every real `s`. Consequently:

- Within each table interval `G` is the quadratic obtained by exactly
  integrating the linear interpolant (trapezoid-rule sums at the nodes plus the
  quadratic correction inside an interval) — not an approximation.
- Outside the table `G` is linear: slope `y(1)` for `s < x(1)` and slope `y(n)`
  for `s > x(n)` (this is the exact integral of the constant extension).
- `X0` may lie anywhere: at a node, inside an interval, or outside the table
  on either side.
- `G` must honour the same `dim` as `F` (only `x_vec(dim)` of the argument is
  used; other components are ignored).
- Tables of any length `n >= 2` must work, with efficient lookup of the
  enclosing interval (e.g. binary search, as the existing tabular `eval` does).
- Results must agree with the closed-form integral to round-off (the hidden
  check uses a relative tolerance of 1e-12, relative to `max(1, |expected|)`).

Example: `x = [0, 1, 3]`, `y = [1, 2, 4]`, `X0 = 0`, `G0 = 0` gives
`G(-1) = -1`, `G(0) = 0`, `G(0.5) = 0.625`, `G(1) = 1.5`, `G(2) = 4`,
`G(3) = 7.5`, `G(4) = 11.5`.

Introduce whatever new `scalar_func` type you need for this antiderivative, and
expose constructors for it through `scalar_func_factories` in the same style as
the existing ones (an `alloc_..._scalar_func` subroutine and a
`new_..._scalar_func` pointer function). Update the documentation comment of
`ALLOC_SCALAR_FUNC_ANTIDERIV` accordingly. The existing constant and polynomial
antiderivative behaviour must be unchanged.

### 2. Product with a constant

`CALL ALLOC_SCALAR_FUNC_PRODUCT (F, G, FG, STAT, ERRMSG)`, with `F` a
`CONST_SCALAR_FUNC` of value `c`, must additionally succeed (`STAT == 0`) when
`G` is

- a `TABULAR_SCALAR_FUNC`, and
- the antiderivative object returned by `ALLOC_SCALAR_FUNC_ANTIDERIV` for a
  tabular function,

returning `FG` with `FG%EVAL(x) == c * G%EVAL(x)` for all `x` (including the
extrapolated regions). The input `G` must not be modified. Existing product
cases must keep working.

### 3. FUNCTION namelist validation

In `function_namelist`, a `type = 'tabular'` FUNCTION namelist whose
`TABULAR_DATA` contains fewer than two data points must be rejected with a fatal
error (via `TLS_fatal`, like the other `TABULAR_DATA` checks there). Tables with
two or more valid, ordered points must continue to be accepted exactly as before.

## Constraints

- Keep the new code within `src/truchas/functions/` and depend only on modules
  those files already use (`kinds`, `scalar_func_class`, the other function
  types, `truchas_logging_services`, etc.). If you add a new source file there,
  also add it to `src/truchas/functions/TruchasFiles.cmake`.
- No internet access is available.
- Your work will be graded by a hidden automated check that you cannot read. It
  compiles the function modules and exercises `ALLOC_SCALAR_FUNC_ANTIDERIV`,
  `ALLOC_SCALAR_FUNC_PRODUCT` (through the existing public factory and tool
  interfaces) and `READ_FUNCTION_NAMELISTS` against the behaviour described
  above.
