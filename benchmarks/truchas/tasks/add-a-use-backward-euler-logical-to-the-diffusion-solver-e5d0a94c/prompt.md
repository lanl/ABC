# Add a backward-Euler option to the Truchas diffusion solver

The Truchas source tree is in your working directory. Truchas is a 3-D multiphysics code written in modern Fortran and built with CMake. The heat-transfer/species-diffusion solver normally uses the **`Adaptive BDF2`** stepping method from the `DIFFUSION_SOLVER` namelist. That integrator lives in the ODE integrator code under `src/truchas/ode/`. Its first step is a trapezoid step, and every later step is a variable-step BDF2 step. Step size is controlled by a predictor error estimate: steps whose predictor error is too large are rejected, and that estimate also picks the next step size.

Add an option that turns this integrator into a plain first-order **backward Euler (BDF1)** integrator. With this option on, each step uses the largest timestep the rest of the code allows. The author called this a simple change for now and said a fuller refactor would come later. You do not need to do that refactor.

## Required behaviour

### 1. New input keyword

- **Namelist:** `DIFFUSION_SOLVER`
- **Keyword:** `USE_BACKWARD_EULER`
- **Type:** logical
- **Default:** `.false.`

Read the keyword like the other namelist variables. It must also work in parallel runs, so make sure every rank gets the value. Pass it on to the adaptive integrator.

The keyword only matters when `STEPPING_METHOD = 'Adaptive BDF2'`, which is the default. With `'Non-adaptive BDF1'` it has no effect. Decks that leave the keyword out, or set it to `.false.`, must behave exactly as they do now. Existing BDF2 regression results must not change.

### 2. Integrator behaviour when `USE_BACKWARD_EULER = .true.`

**Every step is backward Euler, including the first one** (no trapezoid start-up step).

For a step from `t_last` to `t = t_last + h`, the step must:
- solve `f(t, u, (u - u_last)/h) = 0`;
- use the last committed solution `u_last` as the base point;
- use `u_last` as the predictor, which is also the initial guess for the nonlinear solve.

This is the same backward-Cauchy-Euler nonlinear solve the integrator already does, with the step coefficient equal to `h` and the base time equal to `t_last`.

**No predictor-error control.** If the nonlinear solve converges, the step is always accepted, and no step is ever rejected for predictor error. Steps can still fail because the nonlinear solve did not converge. Those failures are handled as before: the step returns a failure and suggests half the step size.

**Next-step-size suggestion.** After a step of size `h` succeeds, the integrator suggests a next step that is:
- at most 4·h, the same maximum growth factor the BDF2 controller uses;
- also limited by a step-size safety cap (below).

The cycle driver then applies its usual limits (`DT_GROW`, `DT_MAX`, output times, and so on). As a result, with no recent nonlinear failures, the time step follows the driver's limits. For example, with `dt_init = 0.0625`, `dt_grow = 2`, `dt_max = 0.25`, the steps are 0.0625, 0.125, 0.25, 0.25, …, and with `DT_CONSTANT` every step is the constant value.

**Step-size safety cap ("safestep").** Add a small helper that remembers recent nonlinear-solve failures, so the integrator does not keep growing back into step sizes that just failed. Required properties:
- Each time a BCE solve fails even with a freshly computed preconditioner, record the failed step size and the time of the failure.
- The cap is a fixed fraction of the smallest step size among the remembered failures. The reference uses 0.5 × (smallest remembered failed step).
- Failures expire, so the cap relaxes over time. The reference:
  - keeps the 10 most recent failures in a ring buffer;
  - discards any failure older than 30 × (current cap) in simulated time.
- If there are no remembered failures, the cap is unlimited.

Only the qualitative behaviour is graded: the cap must be unlimited when no failures have happened. The exact constants are not graded.

### 3. Documentation

Add `Use_Backward_Euler` to the `DIFFUSION_SOLVER` reference-manual page under `doc/reference-manual/`. The entry should give its type and default, say that it overrides `Adaptive BDF2` to use backward Euler at the largest available step, and note that tolerances should be made much tighter, because they are no longer compared against a predictor error.

## How your work will be checked

A hidden check you cannot read will build Truchas from your tree with the standard configure and build scripts. It will then run small heat-conduction decks with `STEPPING_METHOD = 'Adaptive BDF2'`. As a reference point, one such deck is:
- a single hexahedral unit cube with density 1, specific heat 1, and conductivity 1e6, so the cell is effectively lumped;
- initial temperature 3;
- an `htc` thermal BC on all six faces with `htc = 1` and `ambient_temp = 1`, which gives `dT/dt = -6 (T - 1)`;
- tight absolute tolerances.

With `USE_BACKWARD_EULER = .true.`, the final cell temperature must equal the backward-Euler value `T_n = 1 + 2 / Π_i (1 + 6 Δt_i)` to within about 2e-5. The step sizes `Δt_i` are the ones the cycle driver allows: both a constant-`DT_CONSTANT` run and a `DT_INIT`/`DT_GROW`/`DT_MAX`-limited run are checked. Each run must reach its final output time in exactly that number of cycles.

The check also confirms that:
- leaving the keyword out and setting it to `.false.` give identical results;
- existing regression tests still pass (for example `ds1`, `ds3`, `1d-ss-hc-xlinear-hex`).

## Constraints

- No internet access is available. Do not try to download packages or other resources.
- Building: run `/opt/truchas-tools/configure-truchas.sh Release` and then `/opt/truchas-tools/build-truchas.sh`.
- Tests: run `/opt/truchas-tools/test-truchas.sh -R '<regex>'`. It wraps ctest, and `-N` lists tests without running them.
