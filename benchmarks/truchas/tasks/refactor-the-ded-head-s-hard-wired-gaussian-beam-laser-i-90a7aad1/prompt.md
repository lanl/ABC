# Add a simple gaussian laser irradiation profile model to the DED head

Truchas has an additive-manufacturing "DED head" capability (directed energy
deposition): a laser moves along a TOOLPATH, and its absorbed irradiance can be
used as a heat-flux boundary condition through a `FUNCTION` with
`type = 'DED HEAD LASER'`. It is configured by the `DED_HEAD` input namelist.
Currently the DED head's laser is hard-wired to a single model, the *gaussian
beam* model (irradiance from the gaussian beam equation, parameterized by
`LASER_WAVE_LENGTH`, `LASER_WAIST_RADIUS`, `LASER_BEAM_PARAM`).

Generalize the DED head so its laser irradiance model is selectable, and add a
second, simpler model.

## Required design

- Introduce an **abstract laser irradiance class** (`LASER_IRRAD`) defining the
  common interface to laser irradiance models: initialization from a
  `parameter_list`, and a pure function returning the irradiance at a point
  given the offset `(dx, dy, dz)` of that point from the laser position
  (beam axis along z).
- Re-express the existing gaussian-beam model as a concrete extension of that
  class, with **unchanged** numerical behaviour.
- Add a new concrete model with a **constant gaussian profile along the beam
  axis** (described below).
- Provide a factory procedure that allocates and initializes a `LASER_IRRAD`
  object of the right dynamic type from a parameter list (the type is selected
  by a string parameter in that list).
- The DED head object must hold a polymorphic laser irradiance object created by
  that factory, instead of the hard-wired gaussian-beam laser.
- Any new source files must be compiled into Truchas: register them in
  `src/truchas/physics/TruchasFiles.cmake` alongside the other
  `physics/additive_manufacturing/` sources (and keep every file listed there
  existing).
- Keep the existing public interface of the `ded_head_driver` module working:
  `read_ded_head_namelist(lun)`, `ded_head_init(t)`, and
  `alloc_ded_head_laser_func(f)` (the `DED HEAD LASER` scalar function, whose
  value at `x = [t, x, y, z]` is `-LASER_ABSORP * irradiance(r - r_laser(t))`
  while the laser is on, as today).

## The models (SI-consistent units; P = `LASER_POWER`)

With `r² = dx² + dy²`:

1. **`'gaussian'`** (new) — constant gaussian profile, independent of `dz`,
   normalized so that its integral over the plane equals the power P, with
   `sigma = LASER_SIGMA` the 1/e² radius:

   I(dx,dy,dz) = 2P / (π σ²) · exp(−2 r² / σ²)

   (so I(0)/I(σ) = e², and ∫∫ I dx dy = P).

2. **`'gaussian beam'`** (existing, unchanged) — with waist radius w₀,
   wavelength λ, beam quality parameter M²:

   c₁ = w₀²/2, c₂ = π w₀² / (λ M²), w(dz)² /2 = c₄ = c₁ (1 + (dz/c₂)²),
   I = (P/π) · exp(−r²/c₄) / c₄

## `DED_HEAD` namelist contract

Existing variables `TOOLPATH`, `LASER_ABSORP`, `LASER_POWER` keep their current
meaning and requirements. Add:

- `LASER_TYPE` — character string, **required** (no default). Valid values,
  exactly as written (lowercase): `'gaussian'` and `'gaussian beam'`. Any other
  value is a fatal input error, and omitting it is a fatal input error.
- `LASER_SIGMA` — real, required when (and only when) `LASER_TYPE='gaussian'`.
- `LASER_WAVE_LENGTH`, `LASER_WAIST_RADIUS`, `LASER_BEAM_PARAM` — now required
  only when `LASER_TYPE='gaussian beam'` (each one missing is a fatal error in
  that case); not required for `'gaussian'`.

"Fatal input error" means reporting via the usual Truchas fatal-error path
(`TLS_fatal`), which terminates the run.

Example:

```
&DED_HEAD
  toolpath = 'tp1'
  laser_type = 'gaussian'
  laser_absorp = 0.4
  laser_power = 100.0
  laser_sigma = 2.0
/
```

## Grading

There is no internet access. Your work will be graded by a hidden check you
cannot read. The check compiles the additive-manufacturing sources listed in
`TruchasFiles.cmake` (with their dependencies) into a small driver that reads
`DED_HEAD` namelists, initializes the DED head on a stationary, laser-on
toolpath, and evaluates the `DED HEAD LASER` function at a range of offsets for
both laser types, comparing to the formulas above (relative tolerance ~1e-6). It
also checks that an unknown `LASER_TYPE`, a missing `LASER_TYPE`, a missing
`LASER_SIGMA` for `'gaussian'`, and a missing gaussian-beam parameter for
`'gaussian beam'` are each rejected as fatal errors.
