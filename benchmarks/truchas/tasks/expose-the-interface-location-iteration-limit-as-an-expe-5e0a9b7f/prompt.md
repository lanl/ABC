# Fix segfault and expose `location_iter_max` to user input

You are working in a Truchas source tree (Truchas is LANL's 3-D multiphysics code for casting and welding: incompressible flow with free surfaces and volume tracking of material interfaces). Two related changes are needed in how the geometric volume tracker finds interfaces.

## Background

When the volume tracker advects material interfaces, it rebuilds a planar interface in each mixed cell. To do this it finds the plane constant whose truncated cell volume matches the material's volume fraction, using a Brent root find. The find stops after a maximum number of iterations. The volume tracker already reads this limit from its parameter list under the key `location_iter_max`, defaulting to 40. However, users cannot set it from the input file.

If the root find does not converge within the limit, the plane-location routine is supposed to add a diagnostic to an error-message string. The tracker then reports that string as a warning ("Did not converge plane locators in required iterations…") and the simulation keeps going. In practice this path crashes Truchas with a segmentation fault. The routine appends to a deferred-length allocatable character variable that its callers pass in **unallocated**.

## Requirements

1. **New FLOW namelist variable `location_iter_max`** (expert parameter):
   - Namelist: `FLOW`. Keyword: `location_iter_max`. Type: integer.
   - Meaning: the maximum number of iterations allowed to locate the interface plane in a cell.
   - Default: 40. If the keyword is omitted, behaviour must be exactly the same as now.
   - Valid values: `>= 1`. Any value `< 1` (for example 0 or a negative number) must cause a fatal input error while the FLOW namelist is read, so the run aborts with a non-zero exit before any time stepping.
   - A valid value must reach the geometric volume tracker and actually set its plane-location iteration limit. It must also work in parallel runs; the namelist is read on the I/O process only.
   - Document the new parameter in the FLOW namelist reference manual (`doc/reference-manual/FLOW_Namelist/index.rst`), alongside the other expert parameters.

2. **Fix the segfault.** When the plane locator fails to converge, Truchas must not crash. The non-convergence diagnostic should be collected and reported as a warning, and the simulation should continue and finish normally.

## How the result will be judged

A hidden check, which you cannot read, will build Truchas from your tree and run short serial two-fluid advection problems. In these problems a planar interface lies oblique to a uniform prescribed velocity: a 31×31×1 mesh, `prescribed_flow = .true.`, `vol_track_subcycles = 4`, no nested dissection needed. Each problem is run with a different `FLOW/location_iter_max`. The check expects:
- With `location_iter_max = 1` or `3`: the run terminates normally (exit 0), and the final volume-fraction field differs noticeably from the default run, because the root find is now truncated.
- With `location_iter_max = 40`: results identical to running without the keyword.
- With `location_iter_max = 0` or `-5`: the run aborts with a fatal input error while the FLOW namelist is read.

The exact wording of error and warning messages is up to you.

## Constraints

- There is no internet access; do not try to download anything.
- Keep the change focused; do not change the default behaviour of existing input decks.
