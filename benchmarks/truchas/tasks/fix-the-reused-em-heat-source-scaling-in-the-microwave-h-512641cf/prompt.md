# Fix microwave heat scaling to be proportional to power

Truchas's microwave-heating capability (`microwave_heating = T` in `&PHYSICS`) computes a
dielectric (EM) heat source by solving the time-harmonic Maxwell equations, driven by
one or more `wg-port` waveguide-port boundary conditions. The `&MICROWAVE_HEATING`
namelist lets the user make the port input powers piecewise-constant in time through
the `times` and `powers(:,:)` arrays (`powers(n,k)` is the power in watts of port `n`
during the k-th time interval).

To avoid an expensive Maxwell re-solve, when the port powers change but the new power
vector is just a scalar multiple of the power vector the stored heat source was computed
with (and the EM material properties have not changed), the microwave heat solver reuses
its stored heat source and rescales it instead of recomputing it.

## The bug

That rescaling is wrong. The time-averaged dielectric heat density is proportional to
|E|^2, and the incident wave amplitude imposed by a waveguide port scales as the square
root of the port input power, so the heat source must scale **linearly** with the input
power. Currently, after a pure scalar change in waveguide power, the reused heat source
is scaled by the *square* of the power ratio. For example, a single-port problem whose
power drops from 120 W to 30 W gets a heat source 1/16 of the original instead of 1/4,
and a subsequent change to 300 W yields 6.25x the 120 W source instead of 2.5x.

## Requirement

Fix the microwave heat solver so that whenever the stored EM heat source is reused by
scaling, the resulting heat source (the `Joule_P` cell field written to the `.h5`
output) is identical, cell by cell, to what a fresh computation at the new power would
give — i.e. the stored source multiplied by (new power / power it was computed with).
Concretely, for a time-dependent-power run, `Joule_P` in every power interval must
match (to a relative tolerance of about 1e-5 of the field maximum) the `Joule_P` of an
otherwise identical run with that interval's power held constant. This must hold for
consecutive scalings as well (e.g. 120 W -> 30 W -> 300 W, where both later intervals
reuse the source computed at 120 W).

Keep the reuse-by-scaling optimization (do not simply force a re-solve), and do not
change the behaviour of the other cases (first computation, zero power, unchanged power,
property-change recompute), the input format, or the induction-heating solver, whose
scale factor has a different meaning.

## Notes

- There is no internet access.
- Your solution will be graded by a hidden check that you cannot read. It builds
  Truchas in Release mode and runs small single-port microwave-heating problems with
  piecewise-constant power, comparing `Joule_P` against constant-power runs.
- Build/test helpers: `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh`, `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
