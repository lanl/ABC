# Add a time-dependent laser power option to TOOLHEAD

## Background

Truchas' additive-manufacturing support lets a `TOOLHEAD` namelist define a
moving laser heat source (used via a `VFUNCTION` of type `'toolhead-laser'`
feeding an `'oriented-flux'` `THERMAL_BC`). Today the total laser power is a
constant given by the real keyword `laser_power` (units E/T, e.g. W), and it is
required.

For the `laser_type = 'gaussian'` model the irradiance seen at a point is

    q = absorp * fade(t) * P / (2*pi*sigma^2) * exp(-r^2 / (2*sigma^2))

where `absorp` is `laser_absorp`, `fade(t)` is the existing on/off fade factor
(`laser_time_const`), `sigma` is `laser_sigma`, `r` is the distance from the
beam axis, and `P` is the total laser power.

## What to implement

Add the ability to give the laser power as a function of time.

1. **New TOOLHEAD keyword `laser_power_func`** — type: string (case-sensitive,
   up to 31 characters); default: none. Its value is the `name` of a
   `FUNCTION` namelist. That function is evaluated with the simulation time
   `t` as its first (and, for the power, only meaningful) independent
   variable; i.e. the FUNCTION namelist's usual variable convention
   `(t, x, y, z)` applies, and the laser power is `P(t)`.
   - A `FUNCTION` namelist may appear anywhere in the input file (before or
     after the `TOOLHEAD` namelist that references it) and any FUNCTION type
     (e.g. `'tabular'`, `'polynomial'`) must work.

2. **Input validation** (each of these is a fatal input error: Truchas must
   terminate with a non-zero exit status during input processing, without
   running the simulation):
   - both `laser_power` and `laser_power_func` are specified in the same
     TOOLHEAD namelist;
   - neither is specified (this remains an error, as today);
   - `laser_power_func` names a FUNCTION that does not exist.

   The wording of the error messages is up to you.

3. **Physics.** For `laser_type = 'gaussian'`, when `laser_power_func` is
   given, the power `P` in the formula above must be the function value
   `P(t)` evaluated at the *current* time `t` at which the laser flux is
   evaluated (the same time already used for the toolpath position and the
   fade factor) — not a value fixed at initialization. All other factors of
   the formula are unchanged.

4. **Backward compatibility.** When the constant `laser_power` is used, results
   must be unchanged for both laser types (`'gaussian'` and
   `'gaussian beam'`). Consequently a FUNCTION that is constant in time with
   value `P0` must give the same result as `laser_power = P0`.
   Supporting `laser_power_func` for `'gaussian beam'` is optional and will not
   be graded; constant `laser_power` with `'gaussian beam'` must keep working.

Also document the new keyword in the TOOLHEAD namelist section of the
reference manual (`doc/reference-manual/TOOLHEAD_Namelist/index.rst`), and you
may add a regression test under `test/` if you wish (not required).

## How it will be graded

A hidden check you cannot read builds your tree (Release) and runs short
4-rank heat-conduction simulations with a single stationary `'gaussian'`
toolhead (`laser_absorp = 1`, `laser_sigma = 0.2`, `laser_time_const = 1e-5`,
direction `(0,0,-1)`, laser on for the whole run), on a 16^3 mesh of the
cube `[-1,1]^3` rotated 45 degrees, from 300 K to `t = 0.1`. It compares the
final temperature field against the reference implementation for:

- constant `laser_power = 5.0`;
- `laser_power_func` naming a constant-valued polynomial FUNCTION (value 5);
- `laser_power_func` naming a `'tabular'` FUNCTION ramp: 0 for t in [0, 0.05],
  linear to 5 at t = 0.075, 5 thereafter;
- `laser_power_func` naming a `'polynomial'` FUNCTION `P(t) = 2 + 40 t`;

using aggregate temperature statistics with a relative tolerance of 1e-5
(far looser than solver noise, far tighter than any change in power history).
It also runs the three invalid inputs listed in item 2 and requires each to
fail during input processing.

## Environment notes

- There is **no internet access**.
- The provided helpers are `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh` and `/opt/truchas-tools/test-truchas.sh`.
  This 2022-era source tree needs a few small compatibility edits to build and
  run against the container's newer third-party libraries (Petaca, HYPRE,
  Chaco). Those edits are *not* part of the task and must not be committed to
  your solution; the grader applies them itself. To build and try your work,
  use `/opt/abc-runner/build-truchas-compat.sh [SOURCE_TREE] [WORK_DIR]`
  (defaults: `/workspace`, `/tmp/truchas-compat`), which copies your tree to
  `WORK_DIR/src`, applies the edits to the copy, builds the executable in
  `WORK_DIR/build`, and prints the executable path. Run it with e.g.
  `mpiexec -n 4 <exe> -o:<outdir> -f <deck>.inp`. Remember to re-run the helper
  after editing (it re-syncs the copy).
- Existing toolhead decks to start from: `test/toolhead/` and
  `test/oriented-flux/`.
