# Fix: tabular FUNCTION data silently truncated to two points (issue 278)

You are working in a checkout of the Truchas source tree (a 2016 snapshot).

## Bug report

A `FUNCTION` namelist with `type = 'tabular'` defines a piecewise-linear
function from a table of (x, y) pairs supplied in the `TABULAR_DATA` array
(`TABULAR_DATA(1,k)` is the k-th abscissa, `TABULAR_DATA(2,k)` the k-th
ordinate; up to 100 points). Users report that when the table has **more than
two points**, Truchas behaves as if only the **first two** points had been
given: every point beyond the second is silently ignored. For example

```
&FUNCTION
  name = 'kink'
  type = 'tabular'
  tabular_data = 0.0, 0.0,
                 1.0, 1.0,
                 2.0, 10.0,
                 4.0, -2.0
/
```

evaluates to 1.0 at x = 1.5 instead of 5.5. Two-point tables work correctly.

Fix the defect in Truchas's reading of the `FUNCTION` namelist so that tabular
functions use every supplied point.

## Required behaviour

After the fix, for `type = 'tabular'`:

- The number of points is the index of the last point (column of
  `TABULAR_DATA`) that has any value assigned; all points from 1 up to that
  index are used, for any table size from 2 up to the full 100 points.
- The resulting function is the existing tabular function: linear
  interpolation between adjacent table points, held constant at the first/last
  y value outside the table range, and evaluated in the coordinate selected by
  `TABULAR_DIM` (default 1).
- Two-point tables must behave exactly as before.
- The existing input validation must keep working, now applied to the whole
  table. Each of the following must still be a fatal input error (the reader
  must not accept it):
  - no values assigned to `TABULAR_DATA`;
  - the assigned data are not packed — some point at or before the last
    assigned point has an unassigned x or y value (e.g. points 1, 2 and 4
    given but not 3; or only points 3 and 4 given; or point 3 has only an x
    value);
  - the abscissas are not strictly increasing over the full table.
  The exact wording of the error messages is not important.

## Constraints

- Keep the fix within the existing FUNCTION-namelist / function-object code.
  Do not add new module dependencies to the FUNCTION namelist reader.
- The configure/build helper scripts in `/opt/truchas-tools` were written for a
  newer Truchas and may not configure this historical snapshot; you do not need
  a full application build. Compiling the affected Fortran sources directly
  with `gfortran-11` is enough to check your work.
- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It compiles
  the tree's FUNCTION namelist reader and the scalar-function modules it uses,
  reads inputs containing tabular FUNCTION namelists (tables with 2, 3, 4 and
  100 points, including use of `TABULAR_DIM`), compares the evaluated function
  values with the exact piecewise-linear interpolant (relative tolerance
  1e-10), and confirms that the invalid tables listed above are rejected with a
  fatal error.
