# Allow `viscous_implicitness == 0` in the FLOW namelist

Truchas's flow input (the `FLOW` namelist) has an optional real keyword
`viscous_implicitness`. It is the time-centering weight θ applied to the
viscous term in the momentum (flow prediction) step: θ = 1 is fully implicit,
θ = 0.5 is Crank–Nicolson-like, and θ = 0 is a fully **explicit** viscous
treatment. The flow prediction solver already supports θ = 0.

## The bug

When the FLOW namelist is read, `viscous_implicitness` is checked against the
closed interval [0,1] (the fatal message even reads
`VISCOUS_IMPLICITNESS must be in [0,1]`), but the check actually rejects the
value 0. A deck with `viscous_implicitness = 0.0` aborts during input
processing instead of running with explicit viscosity.

## Required behaviour

When the FLOW namelist is read:

- Any `viscous_implicitness` value θ with **0 ≤ θ ≤ 1** (inclusive at both
  ends, e.g. `0`, `0.0`, `1.0e-12`, `0.5`, `1.0`) must be accepted and
  stored, unchanged, as the real-valued `'viscous implicitness'` entry of the
  `'options'` sublist of the flow parameter list that the namelist reader
  builds (this is where the value is passed on to the flow solver today).
- Values **< 0** (including tiny negatives such as `-1.0e-10`) or **> 1**
  (including e.g. `1.0000001`) must still be a fatal input error.
- If `viscous_implicitness` is not given, behaviour is unchanged (no
  `'viscous implicitness'` entry is set).
- Nothing else about the FLOW namelist may change. In particular every other
  keyword keeps its current validation exactly as it is — e.g.
  `solidify_implicitness` must still reject 0 and values > 1 and accept values
  in (0,1]; `courant_number` must still reject 0; `viscous_number` must still
  accept 0.
- Do not introduce new module dependencies into the FLOW namelist reader.

## Notes

- There is no internet access.
- Your work will be graded by a hidden automated check that you cannot read;
  it exercises the FLOW namelist reader with various input values and inspects
  the accept/reject outcome and the stored parameter value.
