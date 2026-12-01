# Add smooth (Akima) interpolation option for tabular functions

Truchas lets users define tabular scalar functions (`TYPE = 'tabular'` in the `FUNCTION` input namelist). These are currently evaluated with piecewise-linear interpolation between the data points. Add an option to use **smooth interpolation** instead: C1 piecewise Hermite cubics, with the node slopes taken from a **modified form of the Akima algorithm** (the variant MATLAB uses in its `tablelookup` function). Linear interpolation stays the default.

The source is in the Truchas tree in your workspace (modern Fortran). The scalar function types, their factories and tools, and the `FUNCTION` namelist reader are all under `src/truchas/functions/`.

## 1. Tabular function type (`tabular_scalar_func`)

- The `tabular_scalar_func(x, y, dim, smooth)` constructor gets a new **optional logical argument named `smooth`**, placed after the existing optional `dim`. If it is absent or `.false.`, behaviour is exactly the same as today (linear). If it is `.true.`, the function uses the smooth interpolant described below.
- Evaluation outside the table works as before for both modes: for `x <= x(1)` return `y(1)`, and for `x >= x(n)` return `y(n)`. Only the variable `x(dim)` of the argument vector is used, also as before.
- **Smooth interpolation.** Inside an interval `[x_j, x_{j+1}]`, with `h = x_{j+1} - x_j`, `s = (x - x_j)/h` and node slopes `t_j`, use the standard cubic Hermite interpolant:

  `f(x) = y_j (2s^3 - 3s^2 + 1) + h t_j (s^3 - 2s^2 + s) + y_{j+1} (-2s^3 + 3s^2) + h t_{j+1} (s^3 - s^2)`

  This reproduces the data values at the nodes and has a continuous first derivative.
- **Node slopes (modified Akima).** Let there be `n` points.
  - If `n == 2`, both node slopes equal the single secant slope `(y2-y1)/(x2-x1)`, so the result matches linear interpolation.
  - Otherwise, form the `n-1` divided differences `d_k = (y_{k+1}-y_k)/(x_{k+1}-x_k)`. Extend the sequence by **two extra values at each end using quadratic extrapolation**, which means linear extrapolation of the differences. At the left end, `d_0 = 2 d_1 - d_2` and `d_{-1} = 2 d_0 - d_1`. At the right end, `d_n = 2 d_{n-1} - d_{n-2}` and `d_{n+1} = 2 d_n - d_{n-1}`.
  - For node `i` (1..n), `d_{i-1}` is the slope of the interval to its left and `d_i` is the slope of the interval to its right. The Akima weights are `wL = |d_{i+1} - d_i|` and `wR = |d_{i-1} - d_{i-2}|`. The slope is `t_i = (wL d_{i-1} + wR d_i) / (wL + wR)`.
  - **Modification (flat-region rule):** if `wL + wR == 0`, the classic Akima choice of equal weights is **not** used. Give all the weight to the more horizontal side instead. If `|d_{i-1}| < |d_i|`, then `t_i = d_{i-1}`. Otherwise `t_i = d_i`, so a tie in magnitude goes to the right-hand slope.
  - Example: for `x = [0,1,2,3,4]` and `y = [0,1,1,1,2]`, the node slopes are `[1.5, 0, 0, 0, 1.5]`. The smooth function gives f(0.25) = 0.3671875, f(0.75) = 0.9140625 and f(3.25) = 1.0859375. Linear interpolation gives 0.25, 0.75 and 1.25.

## 2. Factories and tools

- `alloc_tabular_scalar_func(f, x, y, dim, smooth)` and `new_tabular_scalar_func(x, y, dim, smooth)` in `scalar_func_factories` get the same new optional logical argument `smooth`, in the same position after `dim`. It must be accepted positionally and by keyword. It is passed through to the constructor.
- `alloc_scalar_func_antideriv` (in `scalar_func_tools`): antiderivatives of **smoothed** tabular functions are not supported.
  - For such a function it must **return cleanly** with a non-zero `stat` and a non-empty `errmsg`. It must not abort.
  - Antiderivatives of linear tabular functions must keep working as now.
- `alloc_scalar_func_product` (constant times tabular function) must give the correct product for smoothed tabular functions too. The result must equal `c * f(x)` everywhere.

## 3. `FUNCTION` namelist keyword

Add a new variable `TABULAR_INTERP` to the `FUNCTION` namelist:

- Type: character string. Values are case-insensitive:
  - `'linear'` gives linear interpolation. This is also the default when the variable is not given.
  - `'akima'` gives the smooth interpolation above.
- Any other value is a fatal input error, raised through the usual `TLS_fatal` path like the other invalid inputs in that reader.
- If `TABULAR_INTERP` is set when `TYPE` is not `'tabular'`, issue a warning (via `TLS_warn`) whose message names `TABULAR_INTERP` and says it is ignored, then continue normally. Do not warn when the variable is not given.

## Constraints and notes

- Keep the implementation inside the existing modules in `src/truchas/functions/`. Do not add dependencies on modules outside that directory, apart from what those files already use (for example `kinds`).
- This is an old snapshot of Truchas. The container's CMake configure helper may not work for it. You can check that your changes compile by building the relevant modules directly with `gfortran-11 -cpp -ffree-line-length-none -I src/truchas/utilities ...`; the prebuilt third-party modules are in `/opt/truchas-tpl/lib`.
- There is no internet access.
- Grading is done by a hidden check you cannot see. It builds the function modules, evaluates tabular functions in both modes on a range of tables (including flat regions and tie cases), and checks the factories, product and antiderivative behaviour and the namelist handling described above.
