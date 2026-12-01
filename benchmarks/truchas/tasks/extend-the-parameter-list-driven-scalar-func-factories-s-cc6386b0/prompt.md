# Multivariable polynomials in the parameter-list `scalar_func` factories

## Background

Truchas's `scalar_func` factory module (`scalar_func_factories`, under
`src/truchas/functions/`) provides two higher-level constructors driven by a
petaca `parameter_list`:

- `new_scalar_func(params)` — function returning a `class(scalar_func), pointer`
- `alloc_scalar_func(f, params)` — subroutine allocating a
  `class(scalar_func), allocatable` argument

The `'type'` string parameter selects the kind of function. For
`type = 'polynomial'` these currently only build a single-variable polynomial,
and they read the parameters under the keys `'polynomial coefficients'`,
`'polynomial exponents'` and `'polynomial reference point'`. The codebase
already contains a multivariable polynomial implementation
(`mpoly_scalar_func`, with `new_mpoly_scalar_func` / `alloc_mpoly_scalar_func`
constructors), but the parameter-list factories cannot create one.

## What to do

Change the `'polynomial'` case in **both** `new_scalar_func` and
`alloc_scalar_func` as follows.

### New parameter keys (replace the old ones)

| Key | Type | Required | Meaning |
|---|---|---|---|
| `'poly-coef'` | real(r8) vector, length `nterm` | yes | term coefficients `c_j` |
| `'poly-powers'` | integer vector (length `nterm`) **or** integer matrix (shape `(ndim, nterm)`) | yes | term exponents |
| `'poly-center'` | real(r8) scalar (single-variable case) or real(r8) vector of length `ndim` (multivariable case) | no | expansion center `x0` |

The old keys (`'polynomial coefficients'`, `'polynomial exponents'`,
`'polynomial reference point'`) are no longer what callers will supply; the
factories must work when given only the new keys.

### Behaviour, dispatched on the rank of `'poly-powers'`

1. **Vector `'poly-powers'`** (integer, rank 1): build the existing
   single-variable polynomial, exactly as before:
   `f(x) = sum_j c_j * (x(1) - x0)**e_j`, where `x0` is the scalar
   `'poly-center'`, defaulting to `0.0` when absent. The number of coefficients
   must equal the number of exponents.
2. **Matrix `'poly-powers'`** (integer, rank 2, shape `(ndim, nterm)`, column
   `j` holds the exponents of term `j`): build a multivariable polynomial
   (`mpoly_scalar_func`):
   `f(x) = sum_{j=1..nterm} c_j * prod_{i=1..ndim} (x(i) - x0(i))**e(i,j)`,
   where `x0` is the real vector `'poly-center'` of length `ndim`; when
   `'poly-center'` is absent it defaults to the zero vector of length `ndim`.
   The number of coefficients must equal the number of columns (`nterm`).
3. **Anything else** (e.g. `'poly-powers'` given as a scalar): abort. This
   abort must happen unconditionally, including in Release builds where
   `ASSERT` is compiled out (e.g. use `INSIST`, as the other unsupported cases
   in these routines do).

The petaca `parameter_list` type provides `is_vector(name)` and
`is_matrix(name)` inquiry functions you can use to discriminate. Other function
types (`'constant'`, `'tabular'`, `'smooth ramp'`) must keep working unchanged.

Example: with `poly-coef = [2, 3, -0.5]`,
`poly-powers = reshape([2,1, 0,3, 1,0], [2,3])` and `poly-center = [1, -1]`,
the resulting function is
`f(x,y) = 2(x-1)^2(y+1) + 3(y+1)^3 - 0.5(x-1)`.

## Constraints

- Keep the change within the functions code; do not make
  `scalar_func_factories` depend on additional Truchas modules beyond those it
  (and the function type modules it uses) already depend on, plus
  `parameter_list_type`.
- Public interfaces of `new_scalar_func` and `alloc_scalar_func` stay as they
  are.
- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It builds
  the function modules, constructs parameter lists as described above
  (single-variable and multivariable, with and without `'poly-center'`, using
  both `new_scalar_func` and `alloc_scalar_func`), compares `eval` results with
  the analytic polynomial values to a relative tolerance of about 1e-12, and
  confirms that a scalar `'poly-powers'` causes an abort.
