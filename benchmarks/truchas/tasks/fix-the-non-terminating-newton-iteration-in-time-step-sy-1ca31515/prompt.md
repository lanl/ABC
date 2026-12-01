# Truchas: fix an infinite loop in the time-step synchronization ("soft landing") logic (issue #296)

## Background

Truchas can adjust its time steps over several steps so that one step lands
exactly on a target time (an output time, say). The `time_step_sync` derived
type in module `time_step_sync_type` does this. Its interface is:

- constructor `time_step_sync(n)`: sets the look-ahead range to `n` steps;
- type-bound function `next_time(tstar, t0, h0, h1)`: returns the time `t1`
  of the next step, given target time `tstar` (with `t0 < tstar`), current
  time `t0`, last step size `h0`, and proposed next step size `h1`.

When the target is within the look-ahead range, the step size is cut by a
ratio `r` chosen so that `tstar` is reached in exactly `m` steps of geometric
sizes `h*r, h*r^2, ..., h*r^m`. That means `r` is the root in `(0, 1]` of

    r + r^2 + ... + r^m = a,    where m - 1 < a <= m,  a = (tstar - t0)/h,  m = ceiling(a).

For `m = 1` and `m = 2` this is solved in closed form. For `m >= 3` it is
solved with a Newton iteration that is supposed to run until it has converged
to machine precision.

## The bug

For some admissible inputs (`m >= 3`, `m - 1 < a <= m`) that iteration never
ends. Truchas then hangs forever in `next_time` during an ordinary simulation.
One input that reproduces it:

    ts = time_step_sync(5)
    t1 = ts%next_time(tstar=4.502127907278313_r8, t0=0.0_r8, h0=1.0_r8, h1=1.0_r8)

Here `m = 5` and `a = 4.502127907278313`. The correct result is
`t1 ≈ 0.9652388313078244`.

## What you must do

Fix the root solve so that it **always terminates**, for every admissible
`(m, a)`, while still returning a ratio accurate to machine precision. In
particular:

1. **Termination.** `next_time` must return promptly for every valid input,
   including the example above. Try look-ahead ranges up to at least 20,
   `a` anywhere in `(m-1, m]` (including values within a few ulps of
   either end), and step sizes from about `2^-10` to `2^10`.
2. **Accuracy.** Take `t0 = 0`, `h0 = h1 = h`, `tstar = a*h`, and a
   look-ahead range `>= m`. The ratio `t1/h` that `next_time` returns must
   match the exact real root `r` of `r + ... + r^m = a` to within **8 ulps**
   of `r` (`|t1/h - r| <= 8*spacing(r)`). Converging Newton gets within 1–3
   ulps. Loosening the convergence test until the answer is only roughly
   right is not acceptable.
3. **Existing contract preserved.** Each returned `t1` must satisfy
   `t0 < t1 <= t0 + h1` and `t1 <= tstar`. If you call `next_time`
   repeatedly, feeding back `t0 <- t1` and `h0 <- t1 - t0` with a fixed
   proposed `h1`, the sequence must reach a time that equals `tstar`
   **exactly** (`==`) in a finite number of steps.
4. **Interface unchanged.** Keep the module name `time_step_sync_type`, the
   constructor `time_step_sync(n)`, and the `next_time(tstar, t0, h0, h1)`
   signature and semantics. The module source file must still compile on its
   own against only the `kinds` module (`src/truchas/utilities/kinds.F90`)
   and the `f90_assert.fpp` include. Do not add dependencies on other Truchas
   modules.

## Constraints

- You have no internet access.
- A hidden check, which you cannot read, grades your work. It compiles the
  module and drives `next_time` directly with many inputs like those described
  above. It checks termination (under a time limit), accuracy, and the landing
  contract.
- You may add a test if you want, but nothing requires it.
