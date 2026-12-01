# Add a time constant to DED_HEAD laser power switching

Truchas has an optional additive-manufacturing model, the `DED_HEAD`, which
describes the tool head of a directed-energy-deposition machine. It moves a
laser heat source (`gaussian` or `gaussian beam` irradiance profile) along a
**toolpath**. Toolpath **flag 0** says whether the laser is on or off during
each path segment. Right now the laser power switches instantly: the irradiance
jumps to full power on segments where flag 0 is set and drops to zero where it
is clear.

Your job is to add a user-specified **laser time constant** τ, so that when
flag 0 changes state the power fades exponentially (a first-order relaxation)
instead of switching instantly.

## Required behaviour

### Modulation factor

The DED_HEAD irradiance at time `t` and point `r` must become

    irrad(t, r) = absorp * a(t) * L(r - p(t))

Here `absorp` is the existing laser absorptivity, `L` is the existing laser
irradiance profile, `p(t)` is the toolpath position, and `a(t)` is a
dimensionless modulation factor in [0, 1].

- Let `t0` be the time of the most recent change of flag 0, and `a0` the value
  of `a` at that moment. Then:
  - laser **on** (flag 0 set): `a(t) = 1 - (1 - a0) * exp(-(t - t0)/τ)`
  - laser **off** (flag 0 clear): `a(t) = a0 * exp(-(t - t0)/τ)`
- **Continuity / carry-over.** When flag 0 flips at time `t_s`, the new fade
  starts from the value the factor had at that instant: `a0 = a(t_s)`, computed
  with the old state's formula, and `t0 = t_s`. This holds even if the previous
  fade had not finished. Example: τ = 0.5, laser on at t=0, off at t=2, on
  again at t=4. Then `a(2) = 1 - e^{-4}`, `a(t) = a(2) e^{-(t-2)/0.5}` on
  [2,4], and `a(t) = 1 - (1 - a(4)) e^{-(t-4)/0.5}` on [4,6].
- Changes of any **other** flag (flag 1, 2, …) at a segment boundary must not
  affect the laser or restart the fade.
- **τ = 0** must give the old instantaneous behaviour exactly: `a = 1` when
  flag 0 is set and `a = 0` when it is clear.
- If flag 0 has never changed state anywhere in the toolpath history up to and
  including the current segment, there is no fade. `a = 1` if the laser is on
  and `a = 0` if it is off. (Toolpaths always begin with all flags clear on a
  start segment extending to t = −∞.)

### Initialization at an arbitrary time

The DED_HEAD must be initializable at any simulation time `t`, not just at the
start of the toolpath. This is needed, for example, for restarts.

- Position the toolpath at `t` using the existing toolpath semantics: the
  current segment is the one whose time interval contains `t` but is not
  bounded above by `t`. So if `t` is exactly a segment boundary, the later
  segment is chosen.
- Find the most recent time, at or before the start of the current segment,
  when flag 0 changed state. Treat the laser as having been fully settled in
  its previous state at that moment:
  - if the laser is now on, `a0 = 0`
  - if the laser is now off, `a0 = 1`
  - `t0` is that flip time

  If there was no such flip, use the "no fade" rule above.
- Examples with τ = 0.5 and the toolpath *on [0,2], off [2,4], on [4,6]*:
  - initializing at t=1 gives `a(1) = 1 - e^{-2}`
  - at t=3 gives `a(3) = e^{-2}`
  - at t=5.5 gives `a(5.5) = 1 - e^{-3}`
  - at t=2 gives `a(2) = 1` and `a(2.7) = e^{-1.4}`

  The toolpath search for the most recent preceding flag flip must walk
  *backwards* through the path segments from the current segment.

### Advancing to the next toolpath segment

The simulation driver moves the toolpath on to the next segment at the start of
each simulation phase. This must now go through the DED_HEAD object so it can
update the fade state:

- `next_tp_segment(t)` advances the toolpath to the next segment **only if**
  `t` equals the final time of the current segment. Otherwise it does nothing.
- On advancing, if flag 0 changes, apply the carry-over rule above at time `t`.
  If τ = 0, switch instantly instead.
- Update the existing caller in the physics driver (`drivers.F90`, via the
  DED_HEAD driver's start-of-phase routine) so it passes the current time and
  uses this new procedure. Currently it advances the toolpath directly.

## Interface contract (a hidden test compiles against this)

Module `ded_head_type`, derived type `ded_head`, with these type-bound
procedures:

- `call head%init(params, t)`
  - `params` is a `type(parameter_list)`. It has the existing keys `'toolpath'`
    (name in the toolpath table), `'laser-absorp'`, and sublist `'laser'`
    (`'type'`, `'power'`, `'sigma'`, …), plus the **new real key
    `'laser-time-constant'`** (τ ≥ 0, in the same time units as the toolpath).
  - `t` is `real(r8)`, the initial time, passed as the second argument by
    position.
- `call head%next_tp_segment(t)` with `t` a `real(r8)`.
- `head%laser_irrad(t, r)` returns `real(r8)`. This binding already exists;
  keep its name and signature and apply the factor `a(t)` as above.

Input namelist `DED_HEAD` (module `ded_head_namelist`, routine
`read_ded_head_namelist`, which fills the module parameter list `ded_params`):

- Add the real variable **`LASER_TIME_CONST`**.
- It is required like the other laser variables: report a fatal error if it is
  not given.
- Store it in `ded_params` under the key `'laser-time-constant'`.

Keep the existing module names (`toolpath_type`, `toolpath_factory`
with `alloc_toolpath`, `toolpath_table` with `insert_toolpath`,
`ded_head_type`, `ded_head_namelist`) and their existing public procedures
working. You may add procedures to the `toolpath` type as you see fit.

## Notes

- The hidden check builds the toolpath, laser and DED_HEAD modules together
  with test drivers. Parallel-communication and logging services may be
  stubbed. So keep the dependencies of `ded_head_type` and `ded_head_namelist`
  to what they already use (toolpath, laser, parameter-list and basic utility
  modules).
- Results are compared with the closed-form expressions above to an absolute
  tolerance of 1e-12, using toolpaths built from `setflag`/`clrflag`/`dwell`
  commands, and laser parameters chosen so the peak irradiance is O(1).
- You have no internet access. A hidden check you cannot read will grade your
  work.
