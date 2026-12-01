# Add a "simulation phases" capability to Truchas

Truchas currently runs a simulation as one continuous time integration. Add the
ability to split a run into several **simulation phases**, each starting at a
user-given time. Two things are needed: the time steps must land *exactly* on each
phase start time (without suddenly producing a tiny step just before it), and at
the start of each phase the step size gets reset according to a user-chosen
policy.

Work in the Truchas source tree in your working directory. There is **no internet
access**. Your work is graded by a **hidden check you cannot read**. It compiles
and exercises the two new Fortran modules described below (sections 1 and 2) **on
their own**, outside the full Truchas build. So their names, interfaces, behaviour
and allowed dependencies must match this statement exactly.

## 1. Module `time_step_sync_type` (new)

Create a new source file holding module `time_step_sync_type` and add it to the
build (the `drivers` subsystem is a natural home). It defines a public derived
type `time_step_sync`. Its look-ahead range `N` (an integer) is private.

* **Construction:** `ts = time_step_sync(n)`. This is a generic interface with the
  same name as the type, returning an object whose look-ahead range is `n`
  (n ≥ 1).
* **Type-bound function:** `t1 = ts%next_time(tstar, t0, h0, h1)`. All arguments
  are `real(r8)` (from module `kinds`) and intent(in). The result is `real(r8)`.
  * `tstar` is the target time, and `t0 < tstar` is the current time.
  * `h0 > 0` is the last step size and `h1 > 0` is the proposed next step size.
  * It returns the time at which the next step should end. It does not modify
    `h1`. The caller then takes `t1 - t0` as its step.

Required behaviour. Define `a0 = (tstar-t0)/h0`, `n0 = ceiling(a0)`,
`a1 = (tstar-t0)/h1`, `n1 = ceiling(a1)`. For an integer `m ≥ 1` and a real
`m-1 < a ≤ m`, define the **braking ratio** `r(m,a)` as the positive root of
`r + r**2 + ... + r**m = a`. Then:

* If `n0 ≤ N` and `h0*r(n0,a0) ≤ h1`, take the braked step from the last step:
  the result is `t0 + h0*r(n0,a0)`, or **exactly `tstar`** when `n0 == 1`.
* Otherwise, if `n1 ≤ N`, take the braked step from the proposed step: the result
  is `t0 + h1*r(n1,a1)`, or **exactly `tstar`** when `n1 == 1`.
* Otherwise the result is **exactly `t0 + h1`**, with no adjustment.

So when the target is far away (more than N steps of both `h0` and `h1`), the
function returns exactly `t0 + h1`. Inside the look-ahead window, repeated use
(feeding back `h0 = t1 - t0`) shrinks the steps geometrically. The ratio between
consecutive steps is near one, the steps never exceed `h1` (apart from round-off),
and the sequence reaches `tstar` in the same number of steps that plain stepping
would need to reach or pass it.

For example, with a constant proposal `h1 = h` and `tstar - t0 = (N-1)*h + ε`, the
target is reached in exactly N steps of sizes `h*r, h*r**2, ...`. For N=5 that
gives r ≈ 0.89. For N=1 there is effectively no look-ahead: the result is `tstar`
if `tstar - t0 ≤ h1`, otherwise `t0 + h1`.

Requirements on precision:

* The landing step must return a value **bit-identical** to `tstar`, so that
  callers may compare with `==`.
* "Exactly `t0 + h1`" means the floating-point value of `t0 + h1`.
* The braking ratio must be accurate to near machine precision. Use the closed
  form for m = 1 and m = 2. For larger m use an iterative root solve such as
  Newton's method. Make sure the iteration always terminates.

## 2. Module `simulation_event_queue` (new)

Create module `simulation_event_queue` and add it to the build. It privately holds
a time-ordered queue of events. For now the only events are phase starts.

* **Public type `sim_event`**, with these type-bound functions:
  * `e%time()` returns the event time as `real(r8)`.
  * `e%init_dt(dt_last, dt_next)` takes two `real(r8)` arguments and returns the
    initial step size for the phase that starts at this event, as `real(r8)`:
    * With `PHASE_INIT_DT` given, it returns that value, independent of the
      arguments.
    * With `PHASE_INIT_DT_FACTOR` given, it returns `PHASE_INIT_DT_FACTOR * dt_last`.

    `dt_last` is the final step of the preceding phase. `dt_next` is the step the
    client would otherwise take.
* **`subroutine read_simulation_control_namelist(lun)`** (public, integer `lun`)
  reads the input file open on unit `lun`:
  * Rewind the unit and look for the first `SIMULATION_CONTROL` namelist. Use the
    existing `seek_to_namelist` utility; namelist names are case-insensitive.
  * If the namelist is absent, return quietly and leave the queue empty.
  * The namelist variables are:
    * `PHASE_START_TIMES`: a real array of up to at least 500 values (phase start
      times, in any order).
    * `PHASE_INIT_DT`: a real scalar, the absolute initial step for each phase.
    * `PHASE_INIT_DT_FACTOR`: a real scalar, the initial step as a ratio to the
      last step of the preceding phase.
  * The given start times are stored **sorted ascending**. The same dt policy
    applies to every phase.
  * Fatal errors, each reported via `TLS_fatal` from `truchas_logging_services`:
    * a namelist read error (for example, an unknown variable);
    * no value assigned to `PHASE_START_TIMES`;
    * both, or neither, of `PHASE_INIT_DT` and `PHASE_INIT_DT_FACTOR` given;
    * `PHASE_INIT_DT ≤ 0`;
    * `PHASE_INIT_DT_FACTOR ≤ 0`.
  * Follow the usual Truchas parallel input pattern: the I/O process reads, and
    the values are broadcast.
* **`function next_event(t)`** (public) returns `type(sim_event), pointer`. Its
  argument `t` is an optional `real(r8)`.
  * With `t` present, it returns the first event (in time order) with time
    **strictly greater than** `t`.
  * Without `t`, it returns the event after the one most recently returned.
  * It returns a null pointer when no such event exists, including when the queue
    is empty or the namelist was absent.

## Allowed dependencies for the two modules

The hidden check compiles these two modules against only the following:

* the real `kinds`, `string_utilities`, `input_utilities` (`seek_to_namelist`,
  `NULL_R`, `NULL_I`) and `sort_module` (`sort`) from `src/truchas/utilities`;
* `parameter_list_type` (petaca);
* the `f90_assert.fpp` include file (`ASSERT`/`INSIST`);
* stand-ins for `parallel_communication` (`is_IOP`, `nPE`, `this_PE`,
  `broadcast` for logical/integer/real(r8)/character scalars and rank-1 arrays,
  `global_any`, `global_all`, `global_sum`, `global_minval`, `global_maxval`);
* stand-ins for `truchas_logging_services` (`TLS_info`, `TLS_warn`, `TLS_error`,
  `TLS_fatal`, `TLS_fatal_if_any`).

Do not `use` any other Truchas module (PGSLib, mesh, physics and so on) from
these two modules.

## 3. Wiring (for completeness)

* Call `read_simulation_control_namelist` from the input driver while the input
  file is being read.
* In the main cycle driver, after the normal time-step selection:
  * Before the loop, get the first event after the initial time.
  * If the current cycle starts exactly at the pending event's time, reset `dt`
    with `init_dt(dt_old, dt)` and advance to the next event.
  * While an event is pending, compute the cycle end time with a
    `time_step_sync(5)` object targeting the event time. Otherwise use `t1 + dt`.
  * Set `dt` to the resulting `t2 - t1`.
* Without a `SIMULATION_CONTROL` namelist, behaviour must be unchanged.
