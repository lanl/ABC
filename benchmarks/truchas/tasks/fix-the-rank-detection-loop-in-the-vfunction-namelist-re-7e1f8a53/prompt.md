# Fix VFUNCTION namelist input (TABULAR type)

Truchas reads vector-valued functions from `&VFUNCTION` namelists in the input
file. The scalar `&FUNCTION` namelist has a matching facility. A `VFUNCTION`
with `type = 'tabular'` is meant to define a piecewise-linear vector function
from a table of data. Right now this is broken: **every valid tabular VFUNCTION
is rejected** with the fatal input error `TABULAR_DATA is incomplete`. For example:

```
&VFUNCTION
  name = 'v1'
  type = 'tabular'
  tabular_data(1,:) = 0.0, 1.0, 2.0
  tabular_data(2,:) = 1.0, 3.0, 2.0
/
```

Find the bug in the VFUNCTION namelist input handling and fix it so that valid
tables are accepted and turned into the correct function. All the existing
validation of genuinely bad input must keep working.

## Intended semantics of a TABULAR VFUNCTION

- `TABULAR_DATA` is a real 2-D array declared `tabular_data(10,100)`. Each
  **column** `tabular_data(:,j)` is one data point. **Row 1** holds the
  abscissae x_j. **Rows 2..rank** hold the components of the vector value at
  x_j. Here *rank* is the largest row index containing any user-supplied data.
  The function's vector size is `rank - 1`, so 1 to 9 components.
- The number of points `npts` is the largest column index containing any
  user-supplied data.
- `TABULAR_DIM` (integer, optional, default 1, must be > 0) picks which component
  of the function's argument vector is the independent variable.
- Evaluation is piecewise-linear interpolation in x. Outside the range of the
  table the value is held constant at the end value (the existing evaluation code
  already does this).
- Several VFUNCTION namelists of different types (for example `tabular` and
  `div-radial-cyl-flow`) can appear in one input file. Each must be read
  correctly. Matching of the `type` value is case-insensitive.

## Input that must still be rejected with a fatal input error

- No `TABULAR_DATA` given at all.
- Fewer than two data points.
- No function-value rows, i.e. only row 1 (the abscissae) is given.
- An incomplete table: any entry missing in rows `1..rank` and columns
  `1..npts`. This includes a hole inside a row and a value row that is shorter
  than the others.
- Abscissae that are not strictly increasing.
- `TABULAR_DIM <= 0`.

The exact wording of the error messages does not matter. These cases must still
end with a fatal error (through Truchas's normal fatal-error logging), and the
input must not be accepted.

## Constraints and grading

- The fix belongs in the input-reading logic. Do not change the public
  interfaces of the vector-function modules (the factories, the function table,
  or the tabular vector function type). Do not make the namelist reader depend
  on any additional Truchas modules.
- No internet access is available.
- A hidden check that you cannot read will grade your work. It compiles the
  VFUNCTION reader together with the vector-function modules from your tree. It
  then reads a range of valid and invalid VFUNCTION input decks, and checks two
  things: that invalid decks are rejected, and that the functions built from
  valid decks have the correct vector size and values.
- Note: a full CMake build of this historical source tree may not work with the
  toolchain in this container. If you need to test, `gfortran-11` is available
  for compiling individual source files directly.
