# Enforce zero-normal (slip) velocities and gather ghost velocities in the new flow solver's projection

## Background

Truchas has a new incompressible-flow solver. You select it with `&FLOW_DRIVER new_driver = .true. /` and `&PHYSICS fluid_flow = .false. /`, and you give its boundary conditions in `&FLOW_BC` namelists. Each time step it predicts a velocity, then runs a projection: it builds a face-normal velocity from the predicted cell-centred velocity, solves a pressure-correction Poisson equation, and corrects the face-normal velocities and the cell-centred velocities with the pressure-correction gradient.

A wall with `condition = 'slip'` is a zero-normal-velocity boundary: fluid may slide along the wall, but the normal velocity on those faces must be exactly zero. The flow BC object already gathers these faces as the "zero normal velocity" boundary condition, separate from the `velocity dirichlet` faces. Right now the projection step does not apply this condition. Slip-wall faces end up with non-zero normal fluxes, so mass leaks through the walls and the computed pressure and velocity are wrong.

There is a related parallel problem. After the projection corrects the cell-centred velocity, it only updates the on-process cells. The off-process (ghost) copies of the cell-centred velocity are left stale.

## What to do

Fix the projection step of the new flow solver (`src/truchas/flow/`) so that:

1. **Predicted face velocities:** when the face-normal velocity is assembled from the predicted cell velocity (before the pressure solve), the normal velocity on every zero-normal (`slip`) boundary face is set to exactly zero. This must happen before the face values are communicated to other processes.
2. **Corrected face velocities:** after the pressure-gradient correction of the face velocities, the normal velocity on every zero-normal (`slip`) boundary face is again exactly zero.
3. **Ghost cell velocities:** after the cell-centred velocity has been corrected with the pressure-correction gradient, its off-process (ghost) values are updated from their owning processes. Use the usual Truchas cell-index-partition gather.

Follow the conventions already used in that file, for example how the `velocity dirichlet` faces are handled and how other fields are gathered. Do not change how other boundary-condition types behave.

## Acceptance behaviour

The reference problem is `test/diverging-duct-0/diverging-duct-0.inp`, which uses mesh `test/diverging-duct-0/mesh0.gen`. It models inviscid flow in a 2-D duct that diverges linearly in width from 1 at the inlet (x = 0) to 1.25 at the outlet (x = 10). The mesh is a single line of 50 cells along x. The face sets are:

- face set 1: inlet, `velocity dirichlet` (U, 0, 0) plus `pressure neumann`
- face set 2: outlet, `pressure dirichlet` P_out plus `velocity neumann`
- face set 3: duct walls, `slip`

The fluid has density 1. Inside the duct the initial body velocity is (U, 0, 0). The run goes to t = 20 with the solver settings in that input file.

With your fix, the cell fields at the final output time t = 20 must match the analytic steady solution. Here x is the cell-centroid x coordinate:

- velocity: `u(x) = U / (1 + 0.025 x)`, from continuity
- pressure: `p(x) = P_out + 0.5 * ((U/1.25)^2 - u(x)^2)`, from Bernoulli with ρ = 1. For the stock deck (U = 1, P_out = 0.68) this is `p = 1 - 0.5/(1 + 0.025 x)^2`.

The pass criteria use the `Z_P` (pressure) and `Z_VC` (cell velocity) fields in the HDF5 output, at the last output series (t = 20):

- max over cells of `|p - p_exact| / |p_exact|` ≤ 5.0e-3
- max over cells of `|u_x - u_exact| / u_exact` ≤ 5.0e-3
- the transverse velocity components stay ≤ 5.0e-3 · U in magnitude

The hidden check builds your tree and runs this duct deck with the same mesh, solver settings and `slip` walls. It uses several inlet velocities and outlet pressures, for example U = 1, P_out = 0.68; U = 1, P_out = 1.68; and U = 0.5, P_out = 0.92. Each case runs in serial and on 2 MPI ranks. Every case must meet the criteria above, and the serial and parallel runs must both run to completion. On the unfixed code the pressure error is about 0.8 and the velocity error about 0.25.

## Building and running in this container

This is a 2018-era tree. The stock helpers (`/opt/truchas-tools/configure-truchas.sh` etc.) cannot configure it directly. The Python test drivers under `test/` are Python 2, so `ctest`-driven regression tests do not run here. Use the installed helper instead:

```
truchas-compat-build [SRC_DIR] [OUT_DIR]     # defaults: your tree, /tmp/truchas-compat
```

It copies your tree to `OUT_DIR`, applies toolchain-compatibility patches to the copy only (your tree is never modified), builds it, and prints the path of the Truchas executable. It takes about 20–30 s. Run a case from a directory that holds the deck and mesh, for example:

```
mpirun --oversubscribe -np 2 <exe> diverging-duct-0.inp
```

Output goes to `<deck>_output/<deck>.h5`. `python3` with `numpy` and `h5py` is available for reading it. Fields are under `Simulations/MAIN/Series Data/Series N/` (`CENTROID`, `Z_P`, `Z_VC`), and the `time` attribute is on each series group.

Your changes must keep compiling with that helper.

## Constraints

- There is no internet access.
- A hidden check that you cannot read grades your work. It builds your source tree and compares the computed fields to the analytic solution as described above.
