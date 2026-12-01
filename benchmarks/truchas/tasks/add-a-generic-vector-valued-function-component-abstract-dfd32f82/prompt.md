# Add a generic vector function component parallel to the scalar function component

Truchas has a generic *scalar function* component in `src/truchas/functions`:
an abstract base class `SCALAR_FUNC` (module `scalar_func_class`) representing a
scalar-valued function of a vector argument, concrete implementations such as
`const_scalar_func` and `tabular_scalar_func`, and a `scalar_func_factories`
module of constructor procedures. Add a **generic vector function component**
parallel to it: same design and conventions, but the function value is a real
vector of fixed length.

## Required interface (names are part of the contract)

All reals are `real(r8)` from module `kinds`.

1. **Module `vector_func_class`** — public abstract derived type `vector_func`:
   - a public (accessible from outside the module) integer component `dim`, the
     length of the function's vector value;
   - deferred type-bound function `eval(this, x)`: `x` is `real(r8), intent(in) :: x(:)`;
     returns a `real(r8)` array of length `this%dim` (the full vector value);
   - deferred type-bound function `eval_comp(this, i, x)`: `i` is an
     `integer, intent(in)` component index (1..dim), `x` as above; returns the
     `real(r8)` scalar value of component `i`.

2. **Module `const_vector_func_type`** — public type `const_vector_func`
   extending `vector_func`, with a generic constructor `const_vector_func(const)`
   where `const` is `real(r8) :: const(:)`. The function's value is `const` for
   every argument `x`; `dim = size(const)`.

3. **Module `tabular_vector_func_type`** — public type `tabular_vector_func`
   extending `vector_func`, with a generic constructor `tabular_vector_func(x, y)`
   where `x` is `real(r8) :: x(:)` (n strictly increasing abscissae, n >= 2) and
   `y` is `real(r8) :: y(:,:)` of shape `(dim, n)` — i.e. column `y(:,j)` is the
   vector value at node `x(j)`, so `dim = size(y,1)` and `size(y,2)` must equal
   `size(x)`. Assert these argument conditions with the `ASSERT` macro from
   `f90_assert.fpp` as the scalar version does. Evaluation uses only the first
   component `x(1)` of the argument (any further components are ignored):
   - if `x(1) <= x_1`: value is `y(:,1)`; if `x(1) >= x_n`: value is `y(:,n)`
     (constant extrapolation);
   - otherwise piecewise-linear interpolation on the interval
     `x_j < x(1) <= x_{j+1}`:
     `((x_{j+1}-x(1))*y(:,j) + (x(1)-x_j)*y(:,j+1)) / (x_{j+1}-x_j)`.
   - `eval_comp(i, x)` must equal component `i` of `eval(x)`.

4. **Module `vector_func_factories`** — re-exports `vector_func` publicly and
   provides:
   - `new_const_vector_func(const)` and `new_tabular_vector_func(x, y)`:
     functions returning a `class(vector_func), pointer` to a newly allocated
     object of the corresponding type;
   - `alloc_const_vector_func(f, const)` and `alloc_tabular_vector_func(f, x, y)`:
     subroutines allocating an `class(vector_func), allocatable, intent(out) :: f`
     argument.
   Argument meanings are as for the constructors above.

5. Register the new source files in `src/truchas/functions/TruchasFiles.cmake`
   alongside the scalar function files so they are part of the Truchas library.

## Constraints

- The new modules should depend only on `kinds`, the `f90_assert.fpp` macros
  (i.e. the external `f90_assert` subroutine), each other, and other modules in
  `src/truchas/functions` or the prebuilt petaca TPL (`parameter_list_type`).
  The hidden check compiles the files registered in
  `functions/TruchasFiles.cmake` standalone with `gfortran-11 -cpp` (include path
  `src/truchas/utilities`), so only sources registered there are seen.
- Example: table `x = [-1, 0.5, 2, 6]`, `y(:,1)=[1,10,-3]`, `y(:,2)=[4,0,2]`,
  `y(:,3)=[2,-5,8]`, `y(:,4)=[-6,3,8]` gives `eval([-0.25]) = [2.5, 5, -0.5]`,
  `eval([3.0]) = [0, -3, 8]`, `eval([-50]) = [1,10,-3]`, `eval([1000]) = [-6,3,8]`.
- No internet access is available. Your work is graded by a hidden check you
  cannot read, which exercises the interface above (constructors, factories,
  `dim`, `eval`, `eval_comp`) numerically (relative tolerance ~1e-12).
