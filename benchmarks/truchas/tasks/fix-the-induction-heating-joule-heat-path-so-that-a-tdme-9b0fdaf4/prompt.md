# Fix TDME Joule heat warning status

Truchas (3-D multiphysics casting/welding code, modern Fortran, CMake/Ninja build) supports induction heating. In induction-heating runs, the Joule heat source can be computed with the time-domain Maxwell (TDME) solver: it time-steps the EM equations over successive cycles of the external alternating source field until a periodic steady state is reached, or until `max_source_cycles` (namelist `TDME_JOULE_SOLVER`) cycles have been run. The heat source it returns is the Joule power density time-averaged over the last cycle computed.

## The bug

Running out of source cycles before reaching steady state is meant to be a **recoverable** condition: Truchas should log a warning (the existing warning text contains `not converged to steady-state`) and carry on using the time-averaged Joule heat from the last computed cycle. Right now the warning is logged, but the condition is still passed up as a solver failure. The induction-heating driver then throws away the computed heat and stops the run with a fatal error:

```
Warning: COMPUTE_JOULE_HEAT: not converged to steady-state; continuing anyway.
FATAL: UPDATE_EM_HEAT: induction solver error: not converged to steady-state
```

To reproduce, take `test/em1/em1.inp` (with its two `.gen` mesh files) and change `max_source_cycles = 4` to `max_source_cycles = 1`. Then run it, e.g. `mpiexec -n 1 <build>/src/truchas/t-linux.x86_64.gnu em1_mod.inp`.

## Required behaviour

Fix the TDME Joule-heat path so that a TDME computation that fails to converge to steady state is treated as a successful heat-source update with a warning:

1. The warning is still logged, and its message still contains `not converged to steady-state`.
2. The run carries on and ends normally: exit status 0, `truchas terminated normally` in the log, and no `FATAL` messages.
3. The computed heat source (the average over the last computed cycle) is accepted and handled exactly like a converged result. That means it is used as the Joule heat, and it is cached for later reuse in the same way, so that unchanged source conditions reuse it, a change in source-field strength alone rescales it (heat ∝ strength²), and a zero source gives zero heat. For the modified em1 deck above, the `Joule_P` field over the conducting region (mesh material blocks 11 and 12) must be the cycle-1 average: max ≈ 2.36127e3 W/m³ for t = 0–25 s, exactly 4× that heat for t = 30–50 s (the strength doubles from 2000 to 4000), zero for t = 55–75 s, and a freshly computed cycle-1 average for t ≥ 80 s.
4. Genuine failures must stay fatal. For example, a TDME time-step (linear solver) failure must still abort the run with a non-zero exit. You can trigger one by also setting `max_iter = 1` in `TDME_JOULE_SOLVER`. Any other real solver error must also still abort.
5. Normal behaviour must not change. The existing `em1`, `em2` and `em3` regression tests must still pass.

## Building and testing

- Configure: `/opt/truchas-tools/configure-truchas.sh Release`
- Build: `/opt/truchas-tools/build-truchas.sh`
- Tests: `/opt/truchas-tools/test-truchas.sh -R '^em[123]$'` (forwards arguments to ctest)

The build goes into `$TRUCHAS_BUILD_DIR` (default `/tmp/truchas-build`), and the executable is at `src/truchas/t-linux.x86_64.gnu` inside it.

## Constraints

- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It builds your tree, runs the scenarios described above (the non-converged em1 variant, including its Joule heat values; the time-step failure variant; and the em1–em3 tests), and checks the behaviour listed here.
