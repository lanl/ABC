# Add an `INDUCTION_SOURCE_FIELD` input namelist for induction heating

You are working in the Truchas source tree (a Fortran 2008 multiphysics code;
CMake + Ninja build). The induction-heating (electromagnetics) model computes
Joule heat driven by an external, sinusoidally-varying magnetic source field.
Today the parameters that define that source field are read from the
`ELECTROMAGNETICS` namelist. Pull them out into their own new namelist,
`INDUCTION_SOURCE_FIELD`, and make the induction-heating driver get the
source-field definition from that namelist. Update the reference manual to
match: add a page for the new namelist and remove the moved variables from the
`ELECTROMAGNETICS` page. The docs are not graded.

## Background: the source field

The applied field is a continuous-wave function of frequency f:

    H_ext(tau, x) = sin(2*pi*f*tau) * h(x),   h(x) = A*e + sum_i h_i(x)

Here A is the strength of a uniform field along the unit direction e, and h_i
are the fields of the coils defined by `INDUCTION_COIL` namelists. You can also
give a piecewise-constant source that changes abruptly at heat-transfer times
t_1 < ... < t_n. In that case each source parameter (f, A, and each coil's
`current`) takes n+1 values: one before t_1 and one after each t_i.

## Required input contract

### New namelist `&INDUCTION_SOURCE_FIELD`

There is a single instance. It is **required** whenever the `PHYSICS`
namelist enables `electromagnetics`. If it is missing, that is a fatal input
error.

| Variable | Type | Default | Valid values / rules |
|---|---|---|---|
| `orientation` | string (one character) | `"z"` | `"x"`, `"y"`, or `"z"`, case-insensitive (`"Z"` is the same as `"z"`). This is the direction e of the uniform field and also the axis orientation of the induction coils. Any other value is a fatal input error. |
| `times` | real array | none (optional) | An optional list of n >= 1 heat-transfer times at which the source changes. It must be strictly increasing: a decreasing or repeated value is a fatal error. Support at least 31 values. |
| `frequency` | real array | none (**required**) | Source frequency (cycles per unit time). Every value must be > 0, so a zero or negative value is a fatal error. Omitting it is a fatal error. If `times` has n values, exactly n+1 values are required; if `times` is absent, exactly 1. A wrong count is a fatal error. |
| `uniform_strength` | real array | 0 | Strength A of the uniform field, in the same units as the old `uniform_source`. Optional: if omitted, A = 0 at all times. If given, it must have exactly as many values as `frequency` (n+1), otherwise it is a fatal error. Negative values are allowed. |

These values have exactly the meaning that `symmetry_axis` (for field and coil
orientation), `source_times`, `source_frequency` and `uniform_source` had in the
`ELECTROMAGNETICS` namelist. A deck converted from the old syntax to the new
one must give identical results. The `INDUCTION_COIL` namelists, including the
per-coil `current` count rule relative to `times`, keep working as before.

### Changes to `&ELECTROMAGNETICS`

* Remove `source_times`, `source_frequency` and `uniform_source` from this
  namelist. Using any of them in `&ELECTROMAGNETICS` must now be a fatal
  input error, which is the normal result of an unknown namelist variable.
* Keep `symmetry_axis`, but it now serves only the deprecated legacy boundary
  condition path (`use_legacy_bc = .true.` together with `em_domain_type`). It
  no longer sets the orientation of the source field or the coils;
  `INDUCTION_SOURCE_FIELD/orientation` does that. Legacy-BC decks must keep
  working: give `symmetry_axis` the same value as `orientation` and you should
  get the same Joule heat as the equivalent deck that uses explicit
  `ELECTROMAGNETIC_BC` namelists.
* All other `ELECTROMAGNETICS` variables are unchanged.

### Error behaviour

Each invalid input listed above must make Truchas stop with a fatal error
(non-zero exit status) during input processing, before any EM field
computation starts. The wording of the error messages is up to you.

### Regression decks

Convert the input decks of the EM regression tests `em1`, `em2` and `em3`
(`test/em1/em1.inp`, `test/em2/em2.inp`, `test/em3/em3.inp`) to the new
syntax. Move each deck's source-field settings into an
`&INDUCTION_SOURCE_FIELD` block with `orientation = 'z'`. Do not modify the
golden reference outputs (`test/em*/em*_golden/`) or the mesh files. With the
converted decks the tests must still reproduce those golden results within the
existing tolerances. `em1` uses a time-dependent source (3 times, 4 values
each of frequency and uniform strength); `em3` drives the field with an
induction coil and no uniform field.

## Notes

* Follow the existing namelist-reader conventions in the induction-heating
  code.
* Build and test commands (configure before building):
  * `/opt/truchas-tools/configure-truchas.sh Release`
  * `/opt/truchas-tools/build-truchas.sh` (passes extra arguments to `cmake --build`)
  * `/opt/truchas-tools/test-truchas.sh -R '^em[123]$'` (passes extra arguments to `ctest`)

  The third-party libraries in this image are newer than this tree expects,
  and you may have to work around that to build locally. Grading applies its
  own compatibility handling, so you do not need to commit any TPL
  workarounds.
* There is **no internet access**.
* A **hidden check you cannot see** grades your work. It builds your tree and
  runs the `em1`/`em2`/`em3` regression tests using its own copies of the
  correctly converted decks. It also runs Truchas on variants of the `em2`
  deck to check every rule above: the defaults, case-insensitive orientation,
  orientation changing the field direction, the legacy-BC path, the
  time-dependent input, and that each invalid input (including the removed
  `ELECTROMAGNETICS` variables) is rejected as a fatal input error.
