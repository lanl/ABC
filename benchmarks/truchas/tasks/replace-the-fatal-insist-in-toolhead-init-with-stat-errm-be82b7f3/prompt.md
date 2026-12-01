# Improve error handling in `toolhead%init`

In Truchas's additive-manufacturing support, the `toolhead` derived type (module
`toolhead_type`) has a type-bound procedure `init(this, params)` that builds a
toolhead from a parameter list. The list holds the name of the toolpath to use
(the `'toolpath'` parameter), plus laser parameters. If the named toolpath cannot be
created, `init` currently stops the whole program with a fatal `INSIST` assertion
failure. Make `init` report the error to its caller instead.

## Required behaviour

1. **New interface.** `init` must have this calling form:

   ```fortran
   call head%init(params, stat, errmsg)
   ```
   - `params`: `type(parameter_list)`, as now.
   - `stat`: `integer, intent(out)`. Set to 0 on success, nonzero on failure.
   - `errmsg`: `character(:), allocatable, intent(out)`. On failure it must be
     allocated and hold a non-empty, descriptive message.

   The arguments are passed by position in the order shown.

2. **Missing `'toolpath'` parameter.** If `params` has no `'toolpath'` parameter (or
   it cannot be read as a string), `init` must return with `stat /= 0` and a
   non-empty `errmsg`. It must not abort the program.

3. **Toolpath creation failure.** If the named toolpath cannot be created (for
   example, no toolpath with that name has been defined), `init` must return with
   `stat /= 0`. It must not abort or assert. `errmsg` must say that creating the
   toolpath failed, and it must include the underlying error message from the
   toolpath creation code. For an unknown toolpath, that underlying message
   contains the toolpath name, so the toolpath name must appear in `errmsg`.

4. **Success.** With valid parameters (a defined toolpath, laser sublist, laser
   time constant, and laser direction), `init` must return `stat == 0` and leave
   the toolhead fully usable, as it is now. `init` must keep working when called
   repeatedly in one program, including after an earlier failed call.

5. **Callers.**
   - The TOOLHEAD namelist reader that calls `init` must check the status. If it
     is nonzero, it must stop with a Truchas fatal input error (the usual
     `TLS_fatal` mechanism). The error must carry the namelist's label (e.g.
     `TOOLHEAD[1]`) followed by the error message.
   - The toolhead unit-test program (`test_toolhead_type`) must be updated to the
     new interface. It must check the returned status at each `init` call and
     record a test failure if the status is nonzero. All of its existing tests
     must still pass.

The laser parameter handling, and the other parameter reads in `init`, may stay as
they are. The required change is the error-propagation behaviour described above.

## Notes

- Everything must compile: `init` itself, all of its callers, and the unit test.
- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It builds the
  code, runs the existing toolhead unit test, and calls `toolhead%init` directly
  in the success and failure cases above.
- In this container, configuring Truchas may need a Chaco library that the TPL
  prefix does not contain. Some unrelated source files may also fail to compile
  against the installed Petaca. Neither problem is part of this task, and you do
  not need to fix either one.
