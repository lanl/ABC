# Add a reference temperature to the viscoplastic power-law model

Truchas's solid-mechanics viscoplastic **power-law** model (selected with
`model = 'power law'` in a `VISCOPLASTIC_MODEL` namelist) computes the plastic
strain rate as

    epsdot = A * exp(-Q / (R*T)) * sigma^n

with `A`, `n`, `Q`, `R` given by the namelist variables `PWR_LAW_A`, `PWR_LAW_N`,
`PWR_LAW_Q`, `PWR_LAW_R`. Because `T` appears directly in the Arrhenius factor,
the temperature must currently be on an absolute scale (Kelvin). Add a reference
temperature so that non-absolute scales such as Celsius can be used.

## Required behaviour

1. New `VISCOPLASTIC_MODEL` namelist variable **`PWR_LAW_TREF`** (real, the
   reference temperature `T0`, same units as temperature). It is optional; when
   omitted it defaults to **0**. It is a power-law parameter (applies to
   `model = 'power law'`).
2. The power-law model must use

       epsdot = A * exp(-Q / (R*(T - T0))) * sigma^n

   **everywhere** the Arrhenius factor is evaluated, i.e. consistently in all of
   the model's evaluation paths:
   - the strain rate evaluated from stress and temperature,
   - the preconditioner quantity, d(epsdot)/d(sigma) = A * exp(-Q/(R*(T - T0))) * n * sigma^(n-1)
     (still 0 when n = 0),
   - the path where the temperature is set/cached first and the strain rate is
     then evaluated from stress alone.
3. The value must be available on all MPI ranks (the input file is read on the
   I/O rank only), so parallel runs behave identically to serial ones.
4. Inputs that omit `PWR_LAW_TREF` (or set it to 0) must give exactly the same
   results as before. Negative values of `PWR_LAW_TREF` are allowed; no new
   validation of its value is required.
5. Keep the existing public interfaces of the viscoplastic namelist reader and
   viscoplastic material-model module unchanged (module names, the namelist
   reading routine and its arguments, the model allocation routine, and the
   type-bound strain-rate / preconditioner / set-temperature procedures). Other
   models (MTS, elastic) must be unaffected.
6. Optionally update the reference-manual page for the `VISCOPLASTIC_MODEL`
   namelist to document the new variable.

## Notes

- There is no internet access.
- Your work will be graded by a hidden check you cannot read. It builds Truchas
  from your tree, reads `VISCOPLASTIC_MODEL` namelists (some with
  `PWR_LAW_TREF`, some without) through the normal namelist reader on more than
  one MPI rank, and compares all three evaluation paths of the resulting
  power-law models against the formula above to a relative tolerance of 1e-10.
- Build with `/opt/truchas-tools/configure-truchas.sh Release` followed by
  `/opt/truchas-tools/build-truchas.sh`. Note that the existing solid-mechanics
  regression tests are known to fail in this container independently of this
  change.
