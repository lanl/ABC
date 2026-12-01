# Fix the explicit (inviscid) momentum predictor in the new flow solver

You are working in a checkout of **Truchas**, LANL's 3-D multiphysics code for
casting and welding. The code tree is the current directory (`/workspace`).
The bug is in the **new** incompressible flow solver (`src/truchas/flow/`). You
turn it on with `&PHYSICS fluid_flow = .false. /` together with
`&FLOW_DRIVER new_driver = .true. /`, and you control it through the
`&FLOW_OPTIONS`, `&FLOW_PREDICTOR`, `&FLOW_CORRECTOR` and `&FLOW_BC` namelists.

## The problem (upstream issue #167)

This is the commit you are reproducing: *"Skip predictor matrix creation if
inviscid (fixes #167). This also fixes the explicit velocity update, when there
is no implicit solidification or porosity."*

The flow predictor (module `flow_prediction_type`) gathers the momentum
right-hand side for each velocity component. Then it does one of two things:

* **implicit path:** solve a linear system for the predicted velocity. This
  needs a momentum matrix and a linear solver.
* **explicit path:** no matrix is involved. The predicted velocity is computed
  directly from the right-hand side.

On the current tree this goes wrong in two ways:

1. **Inviscid runs** (`&FLOW_OPTIONS inviscid = .true.`) crash in the first flow
   step. The momentum matrix and its solver are created whenever
   `viscous_implicitness > 0` (the default is 0.5). That happens even for
   inviscid flow, where the predictor never assembles a viscous system. Because
   the matrix exists, the predictor takes the implicit path with an unassembled
   matrix, and the linear solver aborts.
2. **The explicit update is physically wrong.** The accumulated right-hand side
   is a momentum (density times velocity, after the usual volume-fraction
   scaling). The explicit path stores it straight into the velocity without
   dividing by the cell density. The result is only correct when ρ = 1. This
   update is also what runs for viscous flow with
   `&FLOW_OPTIONS viscous_implicitness = 0.0`, which currently fails as well.

## What you must achieve

* Inviscid flow must not build a predictor momentum matrix or solver, and must
  take the explicit predictor path.
* The explicit predictor velocity must equal the momentum right-hand side
  divided by the cell density (`rho_cc`). The explicit path assumes a pure mass
  matrix on the left-hand side. Implicit solidification and porosity terms are
  out of scope.
* Viscous flow with `viscous_implicitness > 0` (the implicit path) must keep
  working exactly as it does now.
* Keep the fix inside the flow solver. Do not change input-deck syntax,
  keyword names, defaults, or output formats.

## How your fix is judged

A hidden check that you cannot read builds your tree and runs several short
4-rank simulations based on the decks in `test/pipe-flow/`. All runs start from
rest, use the `mesh1a*` / `mesh2a` meshes, and must finish normally (exit
status 0, with HDF5 output written at every requested output time). Velocity is
read from the cell-centred `Z_VC` field.

1. **Inviscid pipe flow** (like `pipe-flow-inviscid-1.inp` / `-2.inp`, including
   the 45°-rotated mesh `mesh1a-rotx.gen`). Pipe length L = 1. Inlet pressure p1
   (face set 1), outlet pressure 0 (face set 2), free-slip walls. Density takes
   several values ≠ 1. The exact solution is uniform acceleration from rest:
   `U(t) = (p1 − p2)/(ρ L) · t` along the pipe axis, with zero transverse
   velocity. Combinations checked include p1 = 6 with ρ = 3 (U = 2t), p1 = 6 with
   ρ = 1.5 (U = 4t), and p1 = 2 with ρ = 0.5 (U = 4t). In every cell and at every
   output time (including an early time after two steps and t = 1), the axial
   and transverse velocity errors must each be within a relative tolerance of
   1e-9 of U(t).
2. **Viscous 2-D channel flow** (like `pipe-flow-1.inp`: μ = 3, inlet pressure 3,
   no-slip wall, steady state `u(y) = (1 − y²)/2`). It runs twice:
   * unchanged (implicit viscous predictor, ρ = 1), to t = 1.5;
   * with `viscous_implicitness = 0.0` (fully explicit predictor), ρ = 3,
     `viscous_number = 0.1`, to t = 6.

   In both runs the final axial velocity must match `(1 − y²)/2` to within
   2e-3 in every cell, and the transverse velocity must stay below 1e-8.

## Building and testing in this container

The tree dates from 2018, but the container's toolchain and third-party
libraries are much newer (gfortran 11, HDF5 1.14, HYPRE 2.31, petaca 25.x,
Python 3). The stock `/opt/truchas-tools/configure-truchas.sh` therefore does
not work on the unmodified tree. Use the helper installed by the environment
setup at `/opt/truchas-tools/build-compat.sh` (or `$HOME/bin/build-compat.sh`
if `/opt/truchas-tools` was not writable):

```
/opt/truchas-tools/build-compat.sh /workspace /tmp/mybuild   # prints the truchas executable path
```

It copies the tree to a scratch directory and applies compatibility adjustments
there. These only touch build files and third-party API usage: CMake package
discovery, danu header prototypes, the HYPRE initialisation call, and
mechanical rewrites of petaca `parameter_list%get` calls to the keyword form
`default=`. They do **not** change any flow-solver logic. It then configures
and builds the `truchas_exe` target (about 20 s). Do not
commit those adjustments into your tree; the hidden check applies them itself.
To run a deck, copy it and its mesh into a fresh directory and run
`mpirun --allow-run-as-root --oversubscribe -np 4 <exe> deck.inp`. The output
goes to `<deck>_output/<deck>.h5`, which you can inspect with `h5py`. The
Python-2 ctest drivers in `test/` are not used.

There is **no internet access**.
