# Add shared library option for vector functions

Truchas lets users define vector-valued functions with the `VFUNCTION` input
namelist (currently `TYPE` = `"tabular"`, `"div-radial-cyl-flow"`,
`"toolhead-laser"`). These become `VECTOR_FUNC` class objects (see
`src/truchas/functions/`) that are stored in the vector function table and
later looked up by name (e.g. by the `oriented-flux` thermal BC).

Scalar functions (`FUNCTION` namelist) already support `TYPE = "library"`:
a function dynamically loaded at run time from a user-supplied shared object
library. Add the equivalent capability for vector functions: a new concrete
`VECTOR_FUNC` implementation whose values come from a function in a shared
library, exposed through the `VFUNCTION` namelist as `TYPE = "library"`.

## User-function interface

The library function has a simple Fortran 77 / C compatible interface:

```fortran
subroutine myfun (v, p, r) bind(c)
double precision v(*), p(*), r(*)
```

or equivalently in C:

```c
void myfun (double v[], double p[], double r[]);
```

- `v` is the vector of independent variables (the argument array passed to
  the vector function's evaluation, e.g. `(t, x, y, z)`).
- `p` is the vector of parameter values given by the `PARAMETERS` namelist
  variable (possibly empty).
- `r` is the output: the `dim` components of the function value.

## New `VFUNCTION` namelist variables

| Variable | Type | Default | Meaning |
|---|---|---|---|
| `type` | string | none | add the valid value `"library"` (case-insensitive, like the existing values) |
| `library_path` | string of up to 128 characters | none | path to the shared object library |
| `library_symbol` | string of up to 128 characters | none | symbol name of the function in the library |
| `dim` | integer | none | number of components of the returned vector |
| `parameters` | real vector of up to 16 values | none (empty) | optional parameter values passed as `p` |

Required behaviour:

- For `TYPE="library"` the created function must have dimension (`%dim`)
  equal to `DIM`; its `eval(x)` must return the `DIM` components `r` written
  by the library function called with `v = x` and `p = PARAMETERS`; and
  `eval_comp(i, x)` must return component `i` of that same result.
- Only the parameter values actually given in the namelist are passed (when
  `PARAMETERS` is omitted, an empty parameter vector is used).
- If `LIBRARY_PATH` contains no `/`, it refers to a file in the current
  working directory (i.e. treat it like `./<name>`, the same way the scalar
  `FUNCTION` library type does), not a search of the system library path.
- An unloadable library or a symbol that cannot be found must terminate the
  run with an error (non-zero exit), not silently produce a function.
- The function must be registered in the vector function table under `NAME`
  like the other types, so it can be retrieved by name.
- The namelist must work in parallel: all new variables must be available on
  every MPI rank, and every rank must obtain a working function.
- Dynamic loading support is controlled by the existing CMake option /
  preprocessor macro `ENABLE_DYNAMIC_LOADING` (on by default). Guard the new
  code with it as the scalar version does; when Truchas is built without it,
  `TYPE="library"` must be a fatal input error stating that this executable's
  configuration does not support it. For the other `TYPE` values, setting
  any of the new variables should trigger a warning that it is ignored.
- Also provide factory procedures for the new function type next to the
  existing vector function factories (an "alloc" subroutine that allocates a
  `class(vector_func), allocatable` argument and a "new" function that
  returns a `class(vector_func)` pointer, both taking the library path,
  symbol, dim and optional parameters), and add the new source file to the
  build.
- Existing `VFUNCTION` types must behave exactly as before.
- Update the `VFUNCTION` namelist reference manual page
  (`doc/reference-manual/VFUNCTION_Namelist/index.rst`) to document the new
  type and variables.

## Example

```
&VFUNCTION
  name = 'my-vfunc'
  type = 'library'
  library_path = '/path/to/libuser.so'
  library_symbol = 'myfun'
  dim = 3
  parameters = 2.0, -3.0, 10.0
/
```

## Environment notes

- No internet access is available.
- Build: `/opt/truchas-tools/configure-truchas.sh Release` then
  `/opt/truchas-tools/build-truchas.sh` (tests: `/opt/truchas-tools/test-truchas.sh -R <regex>`).
  The image has no Chaco library; a stub is provided at `/tmp/chaco-stub`, so
  configure with `CHACO_ROOT=/tmp/chaco-stub` in the environment.
- With the Petaca library in this image a handful of unrelated source files
  (e.g. `ode/idaesol_type.F90`, `solver/nlsol_type.F90`, `materials/material_factory.F90`)
  fail to compile, so the full executable cannot be linked. This is a known
  environment issue, not yours to fix; `build-truchas.sh -- -k 0` builds
  everything else. The code under `src/truchas/functions/` must compile.
- Your work will be graded by a hidden check you cannot read. It builds your
  tree, reads `VFUNCTION` namelists (including `TYPE="library"` functions
  with and without `PARAMETERS`, absolute and bare-file-name `LIBRARY_PATH`,
  and an existing type), looks up the functions by name and checks `%dim`,
  `eval` and `eval_comp` against the values computed by a test shared
  library, in serial and on 2 MPI ranks, and checks that a missing symbol
  causes an error exit.
