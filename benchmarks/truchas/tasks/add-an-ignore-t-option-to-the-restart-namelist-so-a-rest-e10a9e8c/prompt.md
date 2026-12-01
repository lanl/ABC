# Truchas: option to reset the initial time on restart

You are working in a Truchas source tree (LANL's 3-D multiphysics casting/welding
code, written mostly in modern Fortran). This is an older 2013 version of the code.

## Background

You restart a Truchas run by giving the executable a restart file
(`-r:<restart file>`, made by the `write_restart` post-processor from a run's
`.h5` output). Right now a restarted run always takes three things from the
restart file and ignores the input deck for them:

- the simulation time `t`,
- the cycle (time-step) number,
- the time step `dt`.

The optional `RESTART` namelist in the input deck already has a logical
`ignore_dt`. When it is true, the run keeps the initial time step from the input
deck (`NUMERICS` `dt_init`) and does not use the restart file's `dt`. Nothing
similar exists for the time. Users want to restart from a saved state (temperature
field and so on), but with the clock reset, so the restarted run counts its time
and cycles as if it were a fresh run.

## What to implement

Add a new logical variable **`ignore_t`** to the **`RESTART`** namelist.

- **Namelist:** `RESTART`
- **Keyword:** `ignore_t`
- **Type:** logical
- **Default:** `.false.`
- On a restart run, the deck may set it like this:
  ```
  &RESTART
    ignore_t = .true.
  /
  ```
  This must be accepted. On the current tree, an unknown keyword makes the code
  fail with "Error reading the RESTART namelist".

Behaviour on a restart run:

1. **`ignore_t = .true.`**: do not take the initial simulation time or the
   initial cycle number from the restart file. Keep the values a non-restart run
   of the same deck would start with. In this version of the code that is
   time `t = 0` and cycle number `0`. Time and cycle number must be reset
   **together**: the run starts at cycle 0 and time 0, and its first output
   (the initial output written at the start of the run) is labelled cycle 0,
   time 0. Everything else that comes from the restart file is still used, in
   particular the temperature/enthalpy and other field state. The initial state
   of the restarted run must be the restart file's state.
2. **`ignore_t` is independent of `ignore_dt`**: with only `ignore_t = .true.`,
   the initial time step is still the restart file's `dt`. With both set to
   `.true.`, the time step comes from the input deck (`dt_init`) and time/cycle
   are reset as above.
3. **`ignore_t = .false.` or no `RESTART` namelist**: behaviour is exactly as
   before. Time, cycle number and (unless `ignore_dt`) `dt` come from the
   restart file.
4. The new value must be available on all processes in a parallel run, just as
   the existing `RESTART` namelist variables are.
5. After the reset, the run must go on normally. Output times listed in the
   `OUTPUTS` namelist are measured on the reset clock. For example, an
   `Output_T` of 1.5 produces an output near simulated time 1.5 counted from 0.
   The run ends at the deck's final output time.

Non-restart runs are not affected by `ignore_t`.

## How you will be graded

A hidden check you cannot see will grade your work. Roughly, it builds the code
from your tree and runs the diffusion problem in `test/restart/ds11.inp`. It
first runs without a restart, then writes a restart file at cycle 45 using
`write_restart`. Then it restarts from that file several times, appending
different `&RESTART` namelists to the deck:

- no namelist, or `ignore_t = .false.`: the first output series must be
  cycle 45 at the restart time, with the restart file's `dt`;
- `ignore_t = .true.`: the first output series must be cycle 0 at time 0 with
  the restart file's `dt`, and the fields must equal the restart file's state;
- `ignore_t = .true.` and `ignore_dt = .true.`: cycle 0, time 0, `dt = dt_init`.

In every case the run must finish normally and reach the deck's final output
time. The check reads the `cycle`, `time` and `time step` attributes of the
output series in the run's `.h5` file. Log-message wording does not matter.

## Building and running (practical notes)

- There is **no internet access**. Do not try to download anything.
- The generic helper scripts under `/opt/truchas-tools` were written for a newer
  Truchas and **cannot configure this 2013 tree**. A helper that builds this
  tree serially with gcc-11 is provided:
  ```
  /tmp/truchas-legacy/build.sh <source-dir> [<build-dir>]
  ```
  The first build takes about 1.5 minutes; rebuilds are incremental. It prints
  the paths of the `truchas` executable (`<build-dir>/src/truchas/t-*`) and
  `write_restart`. It also makes a one-line gfortran-compatibility fix to the
  vendored pgslib (`OPERATOR(.EQ.)` → `OPERATOR(==)` in
  `pgslib_type_module.F`). The hidden check applies the same fix itself, so you
  may keep or drop it.
- Running a case: `cd <dir with ds11.inp and the .g mesh files>;
  <truchas> -o:out ds11.inp`. For a restart, add `-r:<restart file>`.
  `write_restart -l out/ds11.h5` lists the available cycles, and
  `write_restart -n 45 -o restart.45 out/ds11.h5` writes a restart file.
- Keep your change to the Truchas source itself. Do not depend on extra build
  configuration, because the grader uses its own build recipe.
