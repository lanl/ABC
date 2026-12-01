# Add a VFUNCTION option for the flow inflow material (`INFLOW_MATERIAL_FUNC`)

## Background

In Truchas, a `FLOW_BC` namelist of type `'velocity'` or `'pressure'` can bring fluid
into the domain through a boundary. Right now the user controls *what* flows in with one
optional keyword:

- `inflow_material = '<name>'`: every inflow face of the BC brings in 100% of the named
  liquid material.
- If you leave it out, material comes in through a boundary face in the same proportions
  as the volume fractions already in the adjacent cell.

There is no way to give a mixture, or an inflow composition that varies with time or
position on the boundary.

## What to implement

Add a new option to the `FLOW_BC` namelist so the inflow material volume fractions come
from a vector-valued function defined by a `VFUNCTION` namelist.

### Keyword contract

| | |
|---|---|
| Namelist | `FLOW_BC` |
| Variable | `inflow_material_func` |
| Type | string: the `name` of a `VFUNCTION` namelist (31 characters max) |
| Default | none (not set) |
| Applies to | BC `type = 'velocity'` and `type = 'pressure'`, the same as `inflow_material` |

Semantics:

1. **Function arguments.** The function takes the variables `(t, x, y, z)`, in that
   order (so for a `tabular` VFUNCTION, `tabular_dim = 1` means time, `2` means x,
   `3` means y, `4` means z). Evaluate it separately for each inflow boundary face:
   - `x, y, z` is the **centroid of that boundary face**.
   - `t` is the simulation time at the **start of the current volume-tracking sub-cycle**.
     The volume tracker splits each time step `[t_n, t_n + dt]` into
     `vol_track_subcycles` equal sub-steps. Sub-step `i` (1-based) has to use
     `t = t_n + (i-1)*dt/vol_track_subcycles`. A time-dependent function must therefore
     be able to change value partway through a time step. Using `t_n` for every sub-step
     is not acceptable, and neither is using the sub-step midpoint or end.
2. **Function result.** A vector of volume fractions with one component per liquid
   (fluid) phase, plus one component for void if the problem has a `VOID` material.
   Components are ordered as the fluid materials (then `VOID`) appear in the
   `PHYSICS` namelist `materials` list. Non-fluid (solid) materials do not get a
   component.
3. **Inflow fluxes.** Through each inflow face (where the flow enters the domain) and on
   each sub-step, the boundary flux volume of each fluid/void component equals that
   component's evaluated fraction times the full inflow volume through the face for that
   sub-step (|normal velocity| × face area × sub-step dt). If the volume tracker also has
   a lumped non-fluid (solid) component, give it `1 - sum(evaluated fluid/void fractions)`,
   so the per-component flux volumes still add up to the total face flux volume.
4. **Mutual exclusion.** Giving both `inflow_material` and `inflow_material_func` in the
   same `FLOW_BC` namelist is an input error. Truchas must stop with a fatal error
   (non-zero exit status) and must not silently pick one.
5. **Backward compatibility.** `inflow_material = '<name>'` must give exactly the same
   results as before: it is the special case of a constant function equal to 1 for the
   named liquid and 0 for every other component. The default behaviour (neither keyword
   given: flux in proportion to the adjacent cell's fractions) must also stay unchanged.
   Existing validation of `inflow_material` (unknown material, material that is not a
   liquid) must still work.

Inflow material specification is currently only meaningful for the geometric
(interface-tracking) volume tracker. The simple (non-interface-tracking) volume tracker may
keep its existing "not implemented" warning, but it must still compile against any
interface changes you make. Please also update the `FLOW_BC` entry in the reference manual
(`doc/reference-manual/FLOW_BC_Namelist/index.rst`) to document the new variable.

## Examples of expected behaviour

These examples use the 0.75 × 1 × 1 pipe mesh from `test/inflow-bc/mesh1.g`
(domain `[-0.375,0.375] × [-0.5,0.5] × [-0.5,0.5]`, cubic cells of size 0.25, face set 1
= left end x = -0.375, face set 2 = right end), with an inviscid flow, `courant_number = 0.25`,
`vol_track_subcycles = 2`, an inlet `FLOW_BC` of `type='velocity'`, `velocity = 0.25, 0, 0`
on face set 1, and fluids of density 1. Results are at t = 1.5 and should match to about
1e-10:

- **Constant function, void-filled pipe** (`materials = 'water','VOID'`, the setup of
  `test/inflow-bc/inflow-bc-1.inp` with `inflow_material = 'water'` replaced by an
  `inflow_material_func` naming a VFUNCTION that is constantly `(1, 0)`): you get the same
  result as `inflow_material='water'`. The water front is at `x = 0.25 t - 0.375`, the water
  VOF in each cell is the exact overlap of `[−0.375, front]` with the cell, and the x-velocity
  is 0.25 in cells containing water.
- **Mixture into a void-filled pipe** (constant `(0.5, 0.5)`): total water volume
  `0.5 × 0.25 × 1.5 = 0.1875`.
- **Time-dependent switch** (`materials = 'water','oil'`, pipe initially full of water,
  outlet `type='pressure'` on face set 2, `dt_constant = 0.125`, function = water `(1,0)`
  up to t = 0.52 and oil `(0,1)` from t = 0.54 on, linearly interpolated in between): the
  sub-steps start at t = 0, 0.0625, 0.125, …, so oil first comes in on the sub-step that
  starts at t = 0.5625. At t = 1.5 the total oil volume is 0.234375 and all of it is in the
  inlet cell layer (oil fraction 0.9375 there).
- **Ordering follows `PHYSICS%materials`**: with `materials = 'oil','water'` and a constant
  function `(0.25, 0.75)`, the inflow is 25% oil.
- **Position-dependent** (tabular in y, i.e. `tabular_dim = 3`): water where the face
  centroid has y < 0 and oil where y > 0, so no oil ever enters the y < 0 half of the pipe.

## Building and testing

The build toolchain and third-party libraries are already installed. Use:

```
/opt/truchas-tools/configure-truchas.sh Release
/opt/truchas-tools/build-truchas.sh
/opt/truchas-tools/test-truchas.sh -R '<regex>'     # e.g. -R inflow-bc
```

`TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`, and `TRUCHAS_TPL_DIR` are
already set. Your tree is the Truchas checkout you are working in. A full build takes
seconds. The executable ends up at `$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu` and
can be run with `mpiexec -n 4 <exe> -f -o:<outdir> deck.inp`. The existing regression
tests `inflow-bc-1/2/3`, `htvoid1`, `htvoid2` and `htvoid4` cover the legacy inflow paths.

## Constraints

- There is **no internet access**. Do not try to install packages or fetch anything.
- A **hidden check that you cannot read** will grade your work. It builds your tree, runs
  the existing inflow-related regression tests, and runs small input decks like the
  examples above, checking the computed volume fractions and velocities and the fatal
  error for conflicting keywords.
