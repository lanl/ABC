# Support for temperature-dependent emissivity

Truchas's heat-transfer solver has two radiative thermal conditions, set with the `THERMAL_BC` namelist:

* **`type = 'radiation'`**: simple radiation to an ambient environment on boundary faces:
  `q = ε σ ((T − T0)^4 − (T∞ − T0)^4)`
* **`type = 'gap-radiation'`**: radiation across a thin gap on an internal interface:
  `q = ε σ ((T₋ − T0)^4 − (T₊ − T0)^4)`

Here σ is the Stefan–Boltzmann constant and T0 is absolute zero. Both can be set in `PHYSICAL_CONSTANTS`.

You can give the emissivity ε as a constant (`emissivity`) or as a function (`emissivity_func`, the name of a `FUNCTION` namelist). At present an emissivity function can only depend on `(t, x, y, z)`. It cannot depend on temperature. Your job is to add support for **temperature-dependent emissivity** to both conditions. This resolves issue #557.

## Required behaviour

1. **Emissivity function arguments.** For both conditions, evaluate the emissivity function as a function of **`(T, t, x, y, z)`**. Temperature is the first variable, then time, then the face position. Use the same position as now: the face centroid, computed as the average of the face's node coordinates. This is the same argument convention the `interface-htc` condition already uses for its `htc_func`.
   * For `radiation`, `T` is the temperature of the boundary face.
   * For `gap-radiation`, `T` is the **maximum** of the two face temperatures on either side of the interface.
2. **Ambient temperature is unchanged.** For `radiation`, the ambient-temperature function (`ambient_temp_func`) is still a function of `(t, x, y, z)`. Do not change its argument list.
3. **Flux values.** For each face, the computed flux value is still the face area times the flux formula above, using the emissivity from item 1:
   * radiation: `A σ ε(T,t,x) ((T−T0)^4 − (T∞−T0)^4)`
   * gap-radiation: `A σ ε(Tmax,t,x) ((T₁−T0)^4 − (T₂−T0)^4)`, where `T₁` and `T₂` are the first and second faces of the interface link and `Tmax = max(T₁, T₂)`.
4. **Jacobian (derivative) contribution.** These objects also return the derivative of the flux with respect to the face temperature(s), for use in the nonlinear solve. That derivative must now include the term from `dε/dT`:
   * radiation: `d/dT = A σ [ 4 ε (T−T0)^3 + (dε/dT) ((T−T0)^4 − (T∞−T0)^4) ]`
   * gap-radiation:
     * `d/dT₁ = A σ [ 4 ε (T₁−T0)^3 ] + A σ (dε/dT)|Tmax ((T₁−T0)^4 − (T₂−T0)^4)`
     * `d/dT₂ = A σ [ −4 ε (T₂−T0)^3 ] + A σ (dε/dT)|Tmax ((T₁−T0)^4 − (T₂−T0)^4)`

     In each case the `dε/dT` term is added **only** to the side whose temperature is the larger one, i.e. the side that determines `Tmax`. The other side gets only its usual `±4ε(…)^3` term.

   A general `FUNCTION` has no analytic derivative, so approximate `dε/dT` numerically. A centred finite difference with a small, temperature-scaled increment is acceptable, as is any other approach of comparable accuracy. The derivative must agree with the exact expression to a relative accuracy of about 1e-4 or better.
5. **Constant emissivity behaves exactly as before.** With a constant ε the term `dε/dT` is zero, and values and derivatives must match the previous formulas.

## Interfaces that must not change

The two flux objects that implement these conditions are `rad_bndry_func` and `rad_intfc_func`, in `src/truchas/mesh_functions/`. The hidden check builds against them and drives them directly, so keep their public interfaces as they are:

* `init(mesh, sigma, abszero)`
* `add(...)`, which takes `(eps, tamb, setids, stat, errmsg)` for `radiation` and `(eps, setids, stat, errmsg)` for `gap-radiation`
* `add_complete()`
* `compute(t, var)`, where `var` is the array of face temperatures
* the public `index`, `value` and `deriv` components, with their current meanings and shapes

Updating the reference-manual text for `emissivity_func` to describe the new `(T,t,x,y,z)` argument list is welcome, but it is not graded.

## Constraints

* There is no internet access. Work only with the source tree you have.
* A hidden automated check that you cannot read will grade your work. It builds the Truchas library and checks the computed flux values and derivatives of both conditions against the formulas above, for temperature-dependent and constant emissivities.
