# Timer fix for cycle_max = 0

Truchas lets a user set `cycle_max = 0` in the `NUMERICS` namelist, so that the
code reads input, initializes everything (mesh, materials, physics, initial
output) and then terminates without taking any time steps.

Right now such a run does not finish cleanly. It gets through the INITIALIZATION
and EXECUTION phases, prints the "Maximum number of cycles completed ..."
message, enters TERMINATION, and then aborts. Nothing past the `TERMINATION`
banner is printed (no timing summary, no "truchas terminated normally"), and the
process exits with a non-zero status. stderr shows:

```
TIMER_TREE%STOP: current timer is Main Cycle; cannot stop Total
STOP 1
```

The cause is the run's timer bookkeeping. Truchas keeps a nested tree of named
timers (`Total`, `Input`, `Initialization`, `Main Cycle`, ...), and every timer
started must be stopped in properly nested order. On the zero-cycle path that
nesting is broken.

## What to do

Fix this so that:

1. **A `cycle_max = 0` run terminates normally.** Run serially, it must:
   - exit with status 0;
   - get through TERMINATION, reporting `Final Time: ... after 0 steps`;
   - print the usual `TIMING SUMMARY` with the `Total` timer and its nested
     children (such as `Initialization`);
   - end with the normal `truchas terminated normally ...` line;
   - report no timer-nesting error.
2. **Runs with `cycle_max > 0` behave as before.** The main time-stepping loop
   must still be timed by a timer named exactly `Main Cycle`. It must appear in
   the timing summary nested under `Total`, the requested number of steps must
   be taken (`after N steps`), and the run must terminate normally with exit
   status 0.

Every path through the cycle driver should keep timer start/stop calls balanced
and properly nested. You can rephrase the informational message printed on the
zero-cycle path however you like; it is not checked. Leave the format of the
timing summary and the termination messages alone.

## Building and testing

- Configure: `/opt/truchas-tools/configure-truchas.sh Release`
- Build: `/opt/truchas-tools/build-truchas.sh` (passes its arguments on to
  `cmake --build`, so `--target truchas_exe` builds just the executable)
- Tests: `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (passes its arguments
  on to `ctest`)

The executable is `src/truchas/t-linux.x86_64.gnu` in the build directory. Run it
as `<exe> deck.inp`. To reproduce the bug, take a small existing input deck under
`test/` (for example a heat-conduction deck from `test/enthalpy/`) and add
`cycle_max = 0` to its `NUMERICS` namelist.

## Constraints

- There is no internet access.
- A hidden check you cannot read will grade your work. It builds Truchas from
  your tree and runs small serial heat-conduction simulations with
  `cycle_max = 0` and with a small positive `cycle_max`, then checks the
  behaviour described above.
