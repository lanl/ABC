# Add a prototype evaporation heat-flux boundary condition to Truchas heat transport

The Truchas source tree is in your workspace. This is a 2017-era Truchas
(issue #140). Your job is to add a **prototype evaporation boundary-condition
model** to the heat-transport part of the diffusion solver (the "HTSD" heat /
species-diffusion solver). It is configured by a new optional `EVAPORATION`
input namelist.

## Physical model

On the selected boundary faces, an evaporative heat flux leaves the domain. It
depends on the face temperature `T`:

    q(T) = A * T**beta * exp( -Ea / (R*T) )

- `A` is the prefactor (> 0).
- `beta` is the temperature exponent (any real number; defaults to 0).
- `Ea` is the activation energy in J/mol (> 0).
- `R = 8.3144598 J/(mol K)` is the universal gas constant.
- `T` is the face temperature, used exactly as the solver stores it (the
  input temperature units, taken as absolute). Do not shift it by
  `absolute_zero`.
- `q` has the same units and sign convention as the existing `'flux'`
  boundary condition (`DS_BOUNDARY_CONDITION` with `condition = 'flux'`). A
  positive `q` is heat **leaving** the body through the face, so evaporation
  cools the boundary.

The evaporation flux is **added to**, not substituted for, any flux-type
boundary condition already on those faces. A face with a `'flux'` BC of value
`q0` plus evaporation therefore loses `q0 + q(T)` per unit area.

## Input interface: the `EVAPORATION` namelist

The namelist is optional. Only the first occurrence in the input file is used.
Read it only when heat transport is enabled. Variables:

| Variable | Type | Required | Meaning / validation |
|---|---|---|---|
| `PREFACTOR` | real | yes | `A`; must be > 0 |
| `TEMP_EXPONENT` | real | no (default 0) | `beta` |
| `ACTIVATION_ENERGY` | real | yes | `Ea` in J/mol; must be > 0 |
| `FACE_SET_IDS` | integer array (up to 32 values) | yes, at least one | mesh face (side) set IDs where the flux applies |

Example:

```
&EVAPORATION
  prefactor = 1.0e9
  temp_exponent = 1.5
  activation_energy = 41572.3
  face_set_ids = 2, 7
/
```

### Required behaviour

1. If there is no `EVAPORATION` namelist, results must be exactly what they
   are today.
2. These cases must be fatal: Truchas aborts during input/initialization
   instead of running a simulation, and does not report normal termination.
   - `PREFACTOR` missing, or `<= 0`.
   - `ACTIVATION_ENERGY` missing, or `<= 0`.
   - `FACE_SET_IDS` missing or empty.
   - A namelist read error, such as an unknown variable.
   - Any `FACE_SET_IDS` value that is not a face set in the mesh.
   - Any selected face that is not a boundary face.
   - Any selected face that does not also carry a flux-type temperature
     boundary condition (`'flux'`, `'HTC'`, `'radiation'`, or an enclosure
     radiation face). Evaporation on a Dirichlet face, or on a face with no
     flux-type BC, is an error. This holds even if only some of the listed
     face sets are bad.

   The wording of the error messages is up to you.
3. The flux must enter the heat-transport **residual** of the HTSD model,
   integrated over each face (face area × `q(T_face)`), on the selected
   faces.
4. The flux's temperature derivative must also be included consistently.
   Add `area * dq/dT` to the face-diagonal Jacobian contributions in **both**
   of these places:
   - the HTSD **preconditioner**, and
   - the solve for **consistent initial face temperatures** done at startup
     (and when recomputing the initial state derivative).

   For `beta = 0`, `dq/dT = q * Ea/(R T^2)`. In general,
   `dq/dT = q * (Ea/(R T) + beta) / T`. Without these terms the
   initial-state solve can fail outright, or the time integrator needs many
   more nonlinear iterations. Both of those count as failures.
5. The model must work in parallel (MPI, several ranks), with face sets split
   across processes.
6. Register any new source files with the CMake build so the normal build
   compiles them.

The commit that introduced this feature also added a small abstract
"state-dependent boundary function" type: an object holding a list of face
indices plus value and derivative arrays, which it can compute from the
current face-temperature vector. The HTSD model holds such an object and
evaluates it. You may follow that design or another reasonable one; only the
behaviour above is graded.

## How it will be graded

A hidden check you cannot read builds your tree and runs several small
heat-conduction problems on a unit cube `[0,1]^3` hexahedral mesh. The mesh
is the one in `test/1d-ss-hc-xlinear-hex/cube-hex.g`: face set 1 is `x=0`,
set 2 is `x=1`, sets 3–6 are the other sides. The setup:

- Conductivity, density and specific heat are 1.
- Initial temperature is 1000.
- Dirichlet `T=1000` on `x=0`.
- A `'flux'` BC on `x=1`.
- Zero flux on the other sides.
- `EVAPORATION` on face set 2.

Each run goes to steady state with `nlk_preconditioner = 'ssor'`. The final
cell temperatures are then compared with the exact 1-D steady state
`T(x) = 1000 + (Tc - 1000) x`, where `Tc` solves
`1000 - Tc = q0 + q(Tc)` (absolute tolerance 0.1). This is checked:

- in serial and on 2 MPI ranks,
- with `TEMP_EXPONENT` omitted and with it set,
- with and without a non-zero `'flux'` value `q0` on the same faces.

The check also counts the cumulative nonlinear residual evaluations the
time integrator reports in the log (`NFUN` in the `DS:` lines). On the hidden deck, an implementation with the exact derivative in the
preconditioner uses about 860, and the limit is 1000. Leaving it out, or getting it significantly wrong, goes
over. Finally, each invalid input listed above must cause abnormal
termination, and the no-`EVAPORATION` case must be unchanged.

## Building and running in this container

- There is **no internet access**.
- This old tree does not build out of the box with the container's toolchain
  (gfortran 11, HDF5 1.14, no SWIG/Python headers). Use the provided helper:

      build-truchas-compat.sh [SOURCE_TREE] [WORK_DIR]
      # also at /opt/truchas-compat/build-truchas-compat.sh

  It copies the source tree to `WORK_DIR/src` (default
  `/tmp/truchas-compat`), applies small compatibility shims to that copy
  only, configures, and builds the `truchas_exe` target. The last line it
  prints is the path to the Truchas executable. Re-run it after every edit;
  rebuilds are incremental and fast. Your edits must be made in the real
  source tree, not in the helper's copy.
- Run a case with `<exe> deck.inp` (serial) or `mpirun --oversubscribe -np 2
  <exe> deck.inp`, from the directory holding the deck and the mesh. Output
  goes to `deck_output/` (`deck.log` and an HDF5 file `deck.h5`, readable
  with Python `h5py`).
- In this container the `'hypre_amg'` preconditioner aborts. Use
  `nlk_preconditioner = 'ssor'` in your test decks. Harmless `HDF5-DIAG` and
  Exodus version warnings in the terminal output can be ignored.
