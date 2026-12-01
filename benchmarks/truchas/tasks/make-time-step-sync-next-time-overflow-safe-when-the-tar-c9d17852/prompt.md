# Avoid integer overflow from the ceiling function in time-step synchronization

Truchas has a small utility, the `time_step_sync` derived type (module
`time_step_sync_type`, in the drivers area of `src/truchas/`). The drivers use it
to adjust time steps gradually so that one step lands exactly on a target time,
such as an output time. Its type-bound function

```fortran
t1 = ts%next_time(tstar, t0, h0, h1)
```

returns the time of the next step. `tstar` is the target time, `t0 < tstar` is the
current time, `h0` is the last step size, and `h1` is the proposed next step size.
`time_step_sync(n)` builds an object whose look-ahead range is `n` steps. The module
header comments document the intended behaviour.

## The bug

The function works out how many steps of size `h0`, and of size `h1`, it would take
to reach `tstar`. It does this by taking `ceiling` of the real ratios
`(tstar - t0)/h0` and `(tstar - t0)/h1` into a default `integer`. If the target is
many orders of magnitude further away than the step size (for example
`tstar - t0 = 1` with `h0 = 1e-15`), the ratio is larger than `huge(0)`. The
integer conversion then overflows and gives a garbage value, often negative. That
can send control into the "soft landing" branch. The result is a nonsensical next
time (zero, negative, denormal, or tiny steps, or `t1 == t0`), or the
braking-ratio iteration may never terminate.

## What is required

Fix `next_time` so that it is robust for arbitrarily large ratios
`(tstar - t0)/h0` and `(tstar - t0)/h1`. Specifically:

1. **Out-of-range ratios are treated as "beyond the look-ahead range."** If a ratio
   is larger than the look-ahead range `n`, its step count must be treated as
   larger than `n`, however large the ratio is (including ratios far beyond
   `huge(0)`, e.g. `1e150/1e-12`). No integer overflow or undefined conversion may
   happen.
   - In particular, if both ratios are beyond the range, `next_time` must return
     exactly `t0 + h1`. Example: `n = 5`, `tstar = 1`, `t0 = 0`, `h0 = 1e-15`,
     `h1 = 2e-15` must return `2e-15`.
   - If only one ratio is beyond the range, the function must behave exactly as
     the existing branch logic says when that step count exceeds `n`. For
     example, with a tiny `h0` but an `h1` that brings `tstar` within `n` steps,
     the result must be the existing soft-landing result based on `h1`. With a
     tiny `h0` and `h1 >= tstar - t0`, the result must be exactly `tstar`.
2. **In-range behaviour is unchanged, bit for bit.** Wherever the ratios are not
   large enough to overflow, every returned value must stay bit-identical to the
   current code. That includes returning exactly `tstar` (testable with `==`) when
   the target is captured.
3. The documented guarantees still hold. The step `t1 - t0` never exceeds `h1`.
   Calling `next_time` repeatedly, overwriting `h0 = t1 - t0` each time, starting
   from a tiny step (e.g. `1e-16`) far from the target, must advance
   monotonically and eventually hit `tstar` exactly.
4. Keep the public interface unchanged: the `time_step_sync(n)` constructor and
   `next_time(tstar, t0, h0, h1)` with `real(r8)` arguments and result. The module
   must keep compiling on its own, depending only on the `kinds` module and the
   `f90_assert.fpp` include it already uses.

## Notes

- You have no internet access.
- A hidden check that you cannot read will grade your work. It compiles
  `time_step_sync_type.F90` from your tree and calls `next_time` on many inputs,
  with both in-range and far-away targets and look-ahead ranges from 1 to 10. It
  compares the results for exact equality against the behaviour described above.
- You do not need to add tests. You may add one if you like.
