# Implement tabular type functions in the FUNCTION namelist (feature #267)

Truchas input decks define named scalar functions with `&FUNCTION` namelists
(currently `TYPE = 'POLYNOMIAL'`, `'LIBRARY'`, and `'SMOOTH STEP'`). These are
referenced elsewhere in the deck by name, e.g. as boundary-condition data
functions. A function is evaluated on an argument vector whose layout is
`(t, x, y, z)`: component 1 is time, components 2-4 are the spatial
coordinates.

The source tree already contains a piecewise-linear tabular scalar function
type (`tabular_scalar_func`, in the functions subsystem), but it always
interpolates on the first argument component and it cannot be created from
the input file. Add a **`TABULAR`** function type to the FUNCTION namelist and
let the table be interpolated against any chosen component of the argument.

## Input-deck interface

New FUNCTION namelist variables:

| Keyword | Type | Meaning |
|---|---|---|
| `TABULAR_DATA` | real array, shape `(2, N)`, capacity at least 100 points | The table. `TABULAR_DATA(1,j)` is the abscissa x_j and `TABULAR_DATA(2,j)` the ordinate y_j of point j. Because Fortran arrays are column-major, a list `tabular_data = x1, y1, x2, y2, ...` fills points in order; `tabular_data(:,j) = xj, yj` sets point j. |
| `TABULAR_DIM` | integer, optional, default `1` | Which component of the function argument `(t, x, y, z)` is the independent variable: 1 = time, 2 = x, 3 = y, 4 = z. |

`TYPE = 'TABULAR'` is case-insensitive like the existing type values
(`'tabular'`, `'Tabular'`, ... are all accepted).

Example (a flux that varies linearly with the y-coordinate):

```
&FUNCTION
  name = 'steady right flux'
  type = 'tabular'
  tabular_data = -1.0,  2.0
                  1.0, -1.0
  tabular_dim  = 3  ! y-coord
/
```

### Evaluation

With points `(x_1,y_1) ... (x_n,y_n)` and s = argument component `TABULAR_DIM`:
- s <= x_1 gives y_1; s >= x_n gives y_n (constant extrapolation at both ends);
- otherwise linearly interpolate between the two table points bracketing s.

All other argument components are ignored. For the example above,
f(t,x,y,z) = 0.5 - 1.5*y for -1 <= y <= 1, 2 for y < -1, and -1 for y > 1.

### Validation (when TYPE = 'TABULAR')

The number of points is determined from the values the user supplied. Each of
these is a **fatal input error**, reported through Truchas's usual fatal-error
mechanism (`TLS_fatal` in `truchas_logging_services`), so the run stops:
- no values assigned to `TABULAR_DATA`;
- the assigned values are not packed, i.e. the points in use do not fill
  `TABULAR_DATA(:,1:n)` completely with no unassigned entries (e.g. a hole
  before the last assigned point, or an odd number of list values that leaves
  a point's ordinate unassigned);
- the abscissas are not strictly increasing (repeated x values count as
  an error);
- `TABULAR_DIM` was given a value <= 0.

### Other types

If `TABULAR_DATA` or `TABULAR_DIM` is given for a FUNCTION whose type is not
`TABULAR`, issue a warning (via `TLS_warn`) saying it is ignored, and go on to
build the function as usual. This matches what the reader already does for
keywords of the other types. Like all the other namelist variables, the new
variables must be broadcast to every process after the I/O process reads
them.

## Programming interface

Give the `tabular_scalar_func` type a selectable argument component, used
both when building from the namelist and when building in code:
- The `tabular_scalar_func(x, y [, dim])` constructor and the factory
  procedures `alloc_tabular_scalar_func(f, x, y [, dim])` and
  `new_tabular_scalar_func(x, y [, dim])` in `scalar_func_factories` must all
  accept an **optional third integer argument `dim`**: the argument
  component to interpolate on. If it is omitted, the behaviour stays as it is
  now (component 1). Existing two-argument calls must keep working.
- `eval(x)` must use only `x(dim)`. The argument vector only needs to have at
  least `dim` elements.

## Constraints

- The functions-subsystem modules should keep the module dependencies they
  have now (e.g. `kinds`, `string_utilities`, `input_utilities`,
  `parallel_communication`, `truchas_logging_services`, and the other
  functions modules). Do not make them depend on further Truchas modules.
- You may update `test/ds9/ds9.inp` so its `'steady right flux'` function uses
  the tabular form shown above. That form is equivalent to the polynomial
  0.5 - 1.5*y on the domain.
- There is no internet access.
- A hidden check that you cannot read will grade your work. It exercises the
  constructor/factory interface above and reads FUNCTION namelists covering
  correct evaluation, the default `TABULAR_DIM`, each fatal error, and the
  warnings. It does not depend on the exact wording of messages.
