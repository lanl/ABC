# A fix and improvement for the vector-function (`vfunction`) type

Truchas has a family of *vector-valued* functions (`vector_func` class, in
`src/truchas/functions/`). One of them, the **tabular vector function**
(`tabular_vector_func`), is a vector of piecewise-linear interpolants built
from a table: given abscissae `x(1:n)` (strictly increasing, `n >= 2`) and
ordinates `y(1:m, 1:n)`, it returns an `m`-vector. Right now its single
independent variable is always hard-wired to the **first** component `x(1)`
of the argument vector. The `VFUNCTION` input namelist, which builds these
functions from the input file, also handles its table in an awkward way.
Make both of the changes below.

## 1. Choose which argument component the table interpolates against

Add an "argument index" to `tabular_vector_func`. Call it `arg` here (you
can pick the internal name). The function interpolates against `x(arg)`,
not `x(1)`:

- If `t = x(arg)`: when `t <= x_1`, the result is column `y(:,1)`. When
  `t >= x_n`, it is column `y(:,n)`. Otherwise it is the linear interpolant
  on the interval `x_j < t <= x_{j+1}`. This is the same piecewise-linear,
  clamped-at-the-ends rule as today; only the component of the argument
  changes.
- Both `eval` (the whole vector) and `eval_comp` (component `i`) must
  respect `arg`.
- Only `x(arg)` may be accessed. For example, with `arg = 1` it must stay
  valid to pass a size-1 argument array.
- The index is part of the object's value, so it must survive intrinsic
  assignment and sourced allocation (`allocate(g, source=f)`).

Interfaces. All new arguments are optional, and existing callers must keep
working unchanged with the old behaviour (`arg = 1`):

- The structure constructor `tabular_vector_func(x, y [, arg])` takes an
  optional **third** integer argument `arg`, defaulting to 1.
- In module `vector_func_factories`:
  - `alloc_tabular_vector_func(f, x, y [, arg])` takes an optional
    **fourth** integer argument.
  - `new_tabular_vector_func(x, y [, arg])` takes an optional **third**
    integer argument.

  Each one passes `arg` through to the constructor, and the default is 1 when
  it is absent.
- The function's `dim` (the size of the returned vector) is still `size(y,1)`.

## 2. `VFUNCTION` namelist, `TYPE = 'tabular'`

Change how the namelist reader treats `TABULAR_DATA` and `TABULAR_DIM`.
`TABULAR_DATA` is a real array `TABULAR_DATA(10,100)`. Column `j` holds one
table point: row 1 is the abscissa, and rows `2..r` are the function values
at that abscissa.

- **`TABULAR_DIM`** (integer, optional) now selects the **argument
  component** the table interpolates against, i.e. the `arg` index from
  part 1. Its **default is 1**, so by default the table interpolates against
  `x(1)`. This matches what `TABULAR_DIM` already means in the scalar
  `FUNCTION` namelist. A value `<= 0` is a fatal error.
- The **number of function components is no longer given by
  `TABULAR_DIM`**. It is deduced from the data. The number of table points
  `n` is the index of the last column that has any value assigned. The
  number of used rows `r` is the index of the last row that has any value
  assigned. The function then has `r - 1` components, built from
  `x = TABULAR_DATA(1,1:n)` and `y = TABULAR_DATA(2:r,1:n)`. For example, a
  table whose columns each have 10 values (`r = 10`) defines a 9-component
  function. A table with 4 values per column defines a 3-component function.
- Fatal errors. Input is rejected through the usual Truchas fatal-error path
  (`TLS_fatal`), which ends the run with a nonzero exit status and does not
  define the function, when:
  - `TABULAR_DATA` is not specified at all;
  - fewer than two table points (columns) are given;
  - the table has only abscissae (`r < 2`);
  - the table is incomplete or not packed, i.e. any entry in
    `TABULAR_DATA(1:r, 1:n)` is unassigned. This includes columns that have
    fewer values than the others;
  - the abscissae are not strictly increasing;
  - `TABULAR_DIM <= 0`.

  The wording of the error messages is up to you.
- Everything else in the namelist stays as it is (`NAME`, `TYPE`, the
  `DIV-RADIAL-CYL-FLOW` type with `AXIS`, and registration of the function in
  the vector-function table under `NAME`).

## Notes

- Keep the change to the existing source. Do not rename existing public
  procedures or modules.
- There is no internet access.
- A hidden check that you cannot read will grade your work. It compiles the
  vector-function modules in `src/truchas/functions/`, together with their
  in-tree dependencies, using gfortran. It then exercises:
  - the constructor and both factories, with and without `arg`;
  - `eval` and `eval_comp` at interior, node, and out-of-range points;
  - the `VFUNCTION` reader on valid and invalid tables.

  Values are compared to the exact piecewise-linear interpolant with a tight
  relative tolerance (about 1e-10).
