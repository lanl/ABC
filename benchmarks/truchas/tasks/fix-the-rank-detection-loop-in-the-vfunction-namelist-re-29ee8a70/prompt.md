# Fix VFUNCTION namelist input (TABULAR vector functions)

The Truchas source tree is in your working directory. Truchas input decks can
define named vector-valued functions with a `&VFUNCTION` namelist. The reader for
this namelist (`read_vfunction_namelists`, in the `vfunction_namelist` module)
creates each function and stores it in the vector-function table, where
`lookup_func` from `vector_func_table` retrieves it by name.

## The bug

Any `&VFUNCTION` namelist with `TYPE = 'tabular'` is rejected. Even a
well-formed table such as

```
&VFUNCTION
  name = 'vel'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 3.0
  tabular_data(2,:) = 1.0, 3.0, 7.0
  tabular_data(3,:) = -2.0, 0.0, 4.0
  tabular_dim = 2
/
```

aborts with the fatal error "TABULAR_DATA is incomplete". Fix the reader so that
valid tabular input works and invalid input is still rejected.

## Required behaviour for `TYPE = 'tabular'` (TYPE is case-insensitive)

`TABULAR_DATA` is a real array of shape (10, 100). Column `j` is one data point.
Row 1 holds the independent-variable values (the table's x values). Rows 2..R
hold the components of the function value at that point. Entries the user does
not assign stay undefined.

- **Number of points, `npts`**: the index of the last column that has any
  assigned entry. If no entry is assigned at all, it is a fatal error. If
  `npts < 2`, it is a fatal error.
- **Number of rows used, `R`**: the index of the last row (1 to 10) that has any
  assigned entry. It must be at least 2. A table with only row 1 is a fatal
  error.
- **Completeness**: every entry in rows `1..R`, columns `1..npts` must be
  assigned. Any hole is a fatal error. A hole can be in the x row, in an
  interior row (for example, row 3 assigned but row 2 never assigned), or a row
  shorter than the others.
- **Ordering**: the x values in row 1 must be strictly increasing. Otherwise it
  is a fatal error.
- **Result**: the function has dimension `R − 1`. Its value at a point is the
  vector in rows `2..R`, linearly interpolated in x. It is held constant (equal
  to the end value) outside the table's x range. `TABULAR_DIM` (default 1, must
  be > 0) picks which component of the function's argument vector is used as
  the x value. This interpolation and argument selection already exist and must
  keep working.
- Behaviour for the other VFUNCTION type, `div-radial-cyl-flow`, must not
  change. Several VFUNCTION namelists in one input file must all be read.

For the example above: `R = 3`, so the dimension is 2. With argument
component 2 equal to 0.5, the value is (2, −1). With component 2 equal to 2.0, it
is (5, 2).

A table that uses all 10 rows must also work. The result is a 9-component
function.

## Constraints

- Keep the fix within the existing function and namelist sources. Keep the
  public interfaces of `read_vfunction_namelists` and `vector_func_table`
  unchanged. Do not add new module dependencies (new `use` statements of other
  Truchas modules) to `vfunction_namelist.F90`. The grading check compiles these
  function modules on their own.
- Note: this snapshot of the tree is older than the provided
  `/opt/truchas-tools` configure scripts. The full application configure/build
  may not work in this environment. You can compile individual source files
  directly with `gfortran-11 -cpp -ffree-line-length-none -I src/truchas/utilities ...`
  if you want to test your change.
- There is no internet access.
- A hidden automated check will grade your work. You cannot read it. It runs
  valid and invalid VFUNCTION inputs through the reader. It checks which inputs
  are accepted and rejected, and it checks the resulting function dimension and
  interpolated values.
