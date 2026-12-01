# Add a mass-transfer-coefficient (Robin) boundary condition for species diffusion

The source tree is Truchas, LANL's multiphysics casting/welding code, normally at `/workspace/truchas` (the value of `$TRUCHAS_SOURCE_DIR`). Its diffusion solver handles species (solute concentration) transport, and the thermal side already has an external heat-transfer-coefficient condition (`THERMAL_BC` with `type = 'htc'`, which takes `htc`/`htc_func` and `ambient_temp`/`ambient_temp_func`). The `SPECIES_BC` namelist only accepts `type = 'concentration'` (Dirichlet) and `type = 'flux'` (prescribed flux).

Your job is to add a **mass-transfer-coefficient (MTC) boundary condition** for species concentration. It is the species analogue of the thermal HTC condition.

## Required behaviour

### Physics
On the boundary faces Γ where it is applied, the MTC condition sets the outward diffusive species flux to

    -D ∇C · n̂ = h (C − C∞)      on Γ

- `C` is the concentration of the species component on the boundary face.
- `n̂` is the outward unit normal.
- `D` is the species diffusivity.
- `h` is the mass-transfer coefficient.
- `C∞` is the ambient concentration.

When `h > 0` and `C > C∞`, species leaves the domain. The face contribution to the discrete species equation is therefore `area · h · (C_face − C∞)`, with the same sign convention as an outward flux in the existing `flux` BC.

The condition has to enter the nonlinear residual of the species equation. Its derivative with respect to the face concentration, `area · h`, has to go into the diffusion solver's **preconditioner** as well. A large `h` should then converge about as efficiently as the equivalent Dirichlet condition. The contribution must be handled per species component, like the other species BCs.

### Input (`SPECIES_BC` namelist)
- Accept `type = 'mtc'`. As with the existing types, matching is case-insensitive (`'MTC'` also works).
- New namelist variables:
  - `mtc` (real): constant mass-transfer coefficient h.
  - `mtc_func` (character): name of a `FUNCTION` namelist giving h.
  - `ambient_conc` (real): constant ambient concentration C∞.
  - `ambient_conc_func` (character): name of a `FUNCTION` namelist giving C∞.
- Function-valued `h` and `C∞` follow the usual Truchas boundary-function convention: they are functions of `(t, x, y, z)`, evaluated at the boundary face (face centroid) at the current time.
- `face_set_ids`, `name` and `comp` work exactly as they do for the other species BC types. `comp` defaults to 1.
- For `type = 'mtc'`, **exactly one** of `mtc`/`mtc_func` and **exactly one** of `ambient_conc`/`ambient_conc_func` must be given. Giving both members of a pair, or neither, is a fatal input error. The run must terminate abnormally during input processing, before any time step is taken. Error-message wording is up to you.
- Any other variables given with `type = 'mtc'` may be silently ignored, as the existing types do.

### Boundary bookkeeping
MTC faces count toward the existing species BC coverage and overlap checks:
- An MTC BC on faces that are also covered by another species BC of the same component (Dirichlet, flux, or another overlap) is a fatal setup error. The run must stop before time stepping.
- An MTC BC counts as a valid BC for its faces. The existing "incomplete BC specification" check must still catch boundary faces that have no species BC at all.

## How it will be checked
A hidden check that you cannot read will grade the result. It builds your tree and runs short serial (1 MPI rank) species-diffusion problems with the `ssor` diffusion-solver preconditioner. The domain is an internally generated orthogonal hex mesh on [0,1]×[0,3]×[0,0.5], with 10 cells in x. Face sets 1 and 2 are the x=0 and x=1 faces; face sets 3–6 are the other sides and carry zero-flux BCs. Each problem runs to t = 50, which reaches steady state. The check covers:

1. **Steady-state profiles** for constant- and function-valued `mtc`/`ambient_conc`, for one and for two species components (`comp = 1, 2`), with the MTC condition on either the x=0 or the x=1 face. The final cell-centred concentrations (the `phi1`, `phi2` output fields) must match the exact 1-D Robin solution within an absolute error of 1e-6. Example: with `D = 1`, `C = 1` at x=0, and an MTC condition at x=1 with `h = 2` and `C∞ = 0`, the steady solution is `C(x) = 1 − (2/3)x`.
2. **Preconditioner effectiveness.** One case is stiff: `h = 1e5`, `C∞ = 0.25` at x=1, `C = 1` at x=0, `D = 1`. It must reach the analytic steady state, and it must need **no more than 15% more time steps** than the same problem with a Dirichlet condition `C = 0.25` at x=1 (same solver settings).
3. **Input validation.** Each of the following must end the run abnormally before time stepping, without a crash such as a segfault:
   - both `mtc` and `mtc_func`
   - neither of them
   - both `ambient_conc` and `ambient_conc_func`
   - neither of them
   - an MTC face set also used by another species BC
   - a boundary face left without any species BC

The existing `concentration` and `flux` species BCs, and all thermal behaviour, must keep working unchanged.

## Building and running in this environment
- There is **no internet access**.
- The prebuilt third-party stack in `/opt/truchas-tpl` is newer than this Truchas tree. A compatibility overlay has been prepared at `/opt/truchas-compat-tpl` (if it is missing, look for `/tmp/truchas-compat-tpl`). Use it as the TPL directory:

  ```
  export TRUCHAS_TPL_DIR=/opt/truchas-compat-tpl   # TRUCHAS_SOURCE_DIR points at the source tree
  /opt/truchas-tools/configure-truchas.sh Release
  /opt/truchas-tools/build-truchas.sh --target truchas_exe
  ```
  The executable is `$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu` (default build dir `/tmp/truchas-build`).
- Run an input deck from its own directory with `mpirun -np 1 <executable> -f deck.inp`. Output goes to `deck_output/deck.h5`.
- Use `nlk_preconditioner = 'ssor'` in `DIFFUSION_SOLVER`; the `hypre_amg` preconditioner does not work in this environment.
- The Python ctest regression harness does not run in this environment, so test with your own decks.
- An internal mesh can be generated with `&MESH x_axis%coarse_grid = 0.0, 1.0  x_axis%intervals = 10 ... /`.
