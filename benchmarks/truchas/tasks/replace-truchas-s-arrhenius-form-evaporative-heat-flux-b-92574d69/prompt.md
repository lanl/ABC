# Redo the input to the Truchas evaporation model

Truchas has an experimental `EVAPORATION` input namelist. It adds a special heat-flux
boundary condition on selected boundary faces that models heat lost to evaporation of
the material. Right now the flux is an Arrhenius-type function
`f(T) = A T^β exp(-E_a/(R T))`, set by the namelist variables `prefactor`,
`temp_exponent` and `activation_energy`, and it uses a hard-coded gas constant.

Replace this with a physically parameterised model and redo the input to match.

## The model

The evaporative heat flux (energy per unit area per unit time, leaving the domain) is

    q_evap = L * mdot

where `L` is the latent heat of vaporization and `mdot` is the evaporated mass flux. The
mass flux comes from the **Hertz-Knudsen equation**:

    mdot = λ * p_v(T) * sqrt( M / (2 π R T) )

and the vapor pressure `p_v` comes from the **Clausius-Clapeyron equation**:

    p_v(T) = p0 * exp[ (M L / R) * (1/T0 - 1/T) ]

Here `T` is the boundary face temperature (in Kelvin), `M` is the molar mass of the
evaporating material, `R` is the universal gas constant, `λ` is an empirical
condensation factor, `p0` is the ambient pressure, and `T0` is the vaporization
temperature at that pressure. So `p_v(T0) = p0`, and the flux grows with `T`.
In Truchas, a positive `q_evap` means heat leaving the domain through the face,
the same sign convention the current Arrhenius flux uses.

Requirements on the flux evaluation:

- The boundary condition must give both the flux and its exact analytic derivative
  with respect to `T`. The heat-transfer solver uses the derivative in its Newton
  Jacobian and preconditioner, as it does now.
- If a face temperature is **≤ 0**, the flux and its derivative must both be exactly 0
  for that face. The evaluation must not produce NaN or a floating-point exception, and
  the simulation must keep running.

## EVAPORATION namelist (new input contract)

Remove `prefactor`, `temp_exponent` and `activation_energy` completely. A deck that still
uses any of them must fail to read, which is the normal behaviour for an unknown namelist
variable. The namelist variables are:

| Variable | Type | Meaning | Required? | Default | Valid values |
|---|---|---|---|---|---|
| `face_set_ids` | integer list (up to 32) | face sets where the BC applies | required | none | unchanged from current behaviour |
| `vaporization_heat` | real | latent heat of vaporization `L` (energy/mass) | **required** | none | `≥ 0` |
| `vaporization_temp` | real | vaporization temperature `T0` (K) at the ambient pressure | **required** | none | `> 0` |
| `molar_mass` | real | molar mass `M` (mass/mole) | **required** | none | `> 0` |
| `ambient_pressure` | real | ambient pressure `p0` (force/area) | optional | `1.01325e5` (1 atm in SI) | `> 0` |
| `condensation_factor` | real | condensation factor `λ` | optional | `0.1` | `≥ 0` |

A missing required variable, or any value outside its valid range, must stop Truchas
with a fatal input error (nonzero exit status). Boundary values that are valid, such as
`vaporization_heat = 0` or `condensation_factor = 0`, must be accepted. Both give zero
evaporative flux. The wording of the error messages is up to you.

## Universal gas constant

Add a user-settable `gas_constant` variable to the existing `PHYSICAL_CONSTANTS`
namelist. Its default must be the SI value **8.31446261815324** (J/mol·K). Its value
must be > 0; a value ≤ 0 is a fatal input error, like the other checks in that namelist.
The evaporation model must use this constant for `R`, replacing the hard-coded value it
uses now. If a user changes `gas_constant`, the computed evaporation flux must change
to match.

## Regression test

Update the existing regression test deck `test/evap/evap.inp` to the new keywords. The
current deck is set up so the evaporative flux is exactly 1.0 at `T = 3.0`, which
balances the imposed unit heat input. The new-model equivalent is:

```
&EVAPORATION
  face_set_ids = 1
  vaporization_heat = 6.0
  vaporization_temp = 3.0
  molar_mass = 4.157231309 ! R/2
  ambient_pressure = 10.23326703
  condensation_factor = 0.1
/
```

Because of this change, the golden output in `test/evap/evap_golden/` will no longer
match. You can regenerate it if you like, but grading supplies its own copy of this
deck and golden output, produced by a correct implementation of the formulas above with
the default `gas_constant`. Grading compares `Z_TEMP` at a relative tolerance of 1e-7.

## How the work is checked

A hidden check that you cannot read grades the result. It builds your tree and runs:

- the `evap` regression test with the deck above;
- short simulations on a 1-D column whose top face has a constant input flux `q`
  balanced by the evaporation BC, with all other faces adiabatic. The steady-state
  temperature is expected to satisfy `q_evap(T*) = q` to a relative accuracy of
  about 1e-6. These runs cover all-explicit parameters, the defaults for
  `ambient_pressure` and `condensation_factor`, a non-default `gas_constant`, and
  SI-scale parameters;
- a run that starts at a negative temperature, which must run to completion with zero
  evaporative flux;
- decks with missing or invalid values, or with the removed keywords, which must fail;
- decks with `vaporization_heat = 0` or `condensation_factor = 0`, which must run with
  zero evaporative flux.

## Environment notes

- There is **no internet access**.
- Build and test commands: `/opt/truchas-tools/configure-truchas.sh Release`, then
  `/opt/truchas-tools/build-truchas.sh` (a full build is needed before the Python
  regression tests can run), then `/opt/truchas-tools/test-truchas.sh -R '^evap$'`.
  `TRUCHAS_SOURCE_DIR` tells these scripts where the source tree is.
- The prebuilt third-party libraries in this container (Petaca 25.06, HYPRE 2.31) are
  newer than this source tree expects, so a few modules unrelated to this task may not
  compile or run without changes. The grader fixes these on its own copy, so do not
  spend effort on them, and do not count them as part of the task. If you want to
  build and test locally, these are the known fixes:
  `params%name()`/`plist%name()` → `%path()`, `params%set_name(` →
  `params%set_path(`, pass the default to `params%get` in
  `flow/algebraic_turb_model_type.F90` as `default=`, and call `HYPRE_Initialize()`
  before any HYPRE use (for example from `solver/hypre_ext.c`).
