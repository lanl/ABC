# Multi-line warning/error messages in Truchas logging; better EM boundary-condition diagnostic

Truchas (the Fortran multiphysics code in this repository) writes all terminal/log
messages through its logging service module, `truchas_logging_services`
(`src/truchas/utilities/truchas_logging_services.F90`). Its procedures `TLS_warn`,
`TLS_error` and `TLS_fatal` take a message and write it, prefixed with a label
(`"Warning: "`, `"ERROR: "`, `"FATAL: "` respectively), to every log device (the
terminal/stdout and the run's `.log` file). `TLS_warn` and `TLS_error` also accept
a rank-1 character array, in which case every element after the first is written
on its own line indented by blanks to the width of the label, so the message forms
a block to the right of the label.

## Problem

When a **scalar** message contains embedded newline characters (`new_line('a')`,
i.e. ASCII 10), the current code writes it as one record: the text after each
newline lands at column 1, ragged against the label, and a trailing newline
produces a spurious empty line. Error text built with `new_line` therefore looks
broken. This came up with the induction-heating (EM) boundary-face error (issue
#301): the existing one-line `TLS_fatal` message emitted when some EM mesh boundary
faces have no boundary condition is unhelpful, and the improved message needs
several lines.

## Required behaviour

### 1. Newline-aware scalar messages (graded)

For scalar messages passed to `TLS_warn`, `TLS_error` and `TLS_fatal`, split the
message at each newline character and write each segment as a separate output line
on every log device:

- The first line is `label` followed by the first segment.
- Every subsequent line is a run of blanks exactly as long as the label (9 for
  `"Warning: "`, 7 for `"ERROR: "`, 7 for `"FATAL: "`) followed by that segment, so
  the text lines up under the first line's text. Leading blanks inside a segment
  are preserved after the indentation.
- Trailing blanks at the end of the message (e.g. from a fixed-length
  `character(200)` variable) are ignored, exactly as now. Trailing blanks on any
  output line are insignificant (the check ignores them).
- A newline that is the **last** (non-blank) character of the message terminates
  the final line; it does not produce an extra empty line. So `'alpha'//NL` gives
  one line, and `'a'//NL//NL` gives two lines: `Warning: a` and an empty
  (blank-only) line.
- Consecutive newlines in the middle produce an empty (blank-only) line, e.g.
  `'a'//NL//NL//'b'` → `ERROR: a`, blank line, `       b`.
- A leading newline produces a first line consisting of just the label, e.g.
  `NL//'foo'` → `ERROR:` and `       foo`.
- An empty message still produces exactly one line containing just the label.
- A message with no newline is written exactly as today: a single line,
  label + message with trailing blanks trimmed.

Example: `call TLS_error('first line'//new_line('a')//'second line'//new_line('a')//'third line')` writes

```
ERROR: first line
       second line
       third line
```

The existing array-message behaviour of `TLS_warn`/`TLS_error`, `TLS_info`,
and `TLS_fatal`'s termination behaviour (writes the message, then terminates
with non-zero exit status) must remain unchanged.

### 2. Improved EM boundary-face message (not machine-graded)

In the induction-heating code, where boundary faces of the EM mesh without a
boundary condition are detected and written to `em_no_bc.vtk` before calling
`TLS_fatal`, replace the current single-line message with a multi-line one (using
the new capability) that says unexpected EM mesh boundary faces were found and
lists the likely causes — an invalid EM domain specification (check
`EM_domain_type` and `symmetry_axis`), or volumes that were not imprinted and merged
in Cubit before meshing — and tells the user that the faces were written to the
named Paraview/VTK file for visualization. Exact wording is up to you.

## Constraints and grading

- There is **no internet access**.
- The result is graded by a **hidden check you cannot read**. It compiles
  `truchas_logging_services.F90` directly with gfortran, together with the
  repository's `truchas_env` and `string_utilities` modules and stand-in versions of
  the other modules it currently uses (`parallel_communication`,
  `truchas_danu_output_data`, `pgslib_module`, `utilities_module`), and drives
  `TLS_warn`/`TLS_error`/`TLS_fatal`/`TLS_info` through their existing public
  interfaces, checking the lines written both to stdout and to the `.log` file. So:
  keep the public interface unchanged, and do **not** add new module dependencies
  (`use` of modules other than those listed above or intrinsic modules) to
  `truchas_logging_services.F90`.
- The full CMake configure of Truchas may not succeed in this container; compiling
  the module and a small driver directly with `gfortran -cpp` is a sufficient way
  to test your change.
