# Add a porous-media drag option to the Truchas flow solver

Truchas is a multiphysics casting/welding code, and its source tree is in your working directory. Its incompressible flow solver needs a **porous drag** option for two-phase mushy-zone flow in solidification problems. Use the basic **Voller–Prakash (1987)** model ("A fixed grid numerical modelling methodology for convection-diffusion mushy region phase-change problems", IJHMT 30(8)). The old Truchas flow solver had this feature, and the current flow solver (`src/truchas/flow/`) should get it back. The current momentum predictor already has placeholders where porous drag would go.

## Physics

In the mushy zone, liquid is treated as flowing through a porous medium formed by a fixed solid matrix. The momentum equation gets an extra drag force (per unit volume of liquid):

    F_d = - mu * D0 * (1 - lambda)^2 / lambda^3 * u

- `lambda` is the cell's liquid (fluid) volume fraction, i.e. the total volume fraction of fluid materials in the cell.
- `mu` is the cell's fluid viscosity, the same cell-centred viscosity the flow solver already computes.
- `u` is the cell-centred fluid velocity.
- `D0` is a user-supplied coefficient with dimension 1/L².

The force applies in fluid cells that are only partly liquid (`0 < lambda < 1`). It vanishes identically for `lambda = 1`. Cells with no fluid (solid/void) are already excluded from the momentum solve and must stay at rest. The drag acts on each velocity component independently, so it never couples components.

### Time discretization (theta-method)

Discretize the velocity in the drag term with the theta-method:

    u = (1 - theta) * u_n + theta * u_{n+1}

- `u_n` is the cell velocity at the start of the step.
- `u_{n+1}` is the velocity from the predictor stage.
- `theta = 1` is fully implicit, `theta = 1/2` is the trapezoid rule, and `theta = 0` is explicit.

The implicit part goes on the left-hand side of the velocity predictor's linear systems, and the explicit part on the right-hand side. Treat it the same way the existing viscous and solidification terms are treated.

Concrete consequence: take a cell where the liquid fraction `lambda`, density `rho`, viscosity `mu` and pressure gradient are uniform, there is no viscous stress, and the time step `dt` is constant. Let `a = mu*D0*(1-lambda)^2/(lambda^3*rho)` and `g = -(dp/dx)/rho`. The x-velocity must then follow exactly

    u_{n+1} = ( u_n * (1 - (1-theta)*a*dt) + dt*g ) / (1 + theta*a*dt)

This recurrence converges to the analytic solution `u(t) = (g/a)(1 - exp(-a t))`. Its steady state is Darcy flow with the Carman–Kozeny permeability `1/D(lambda)`.

## Input interface (FLOW namelist)

Add three new variables to the existing `FLOW` namelist:

| Keyword | Type | Default | Valid values | Meaning |
|---|---|---|---|---|
| `porous_drag` | logical | `.false.` | | Enables the drag term. It only applies to viscous flow (`inviscid = .false.`). |
| `drag_coef` | real | none | `> 0` | The coefficient `D0` (1/L²). It is **required** when `porous_drag` is true. |
| `drag_implicitness` | real | `1.0` | `[0, 1]` | The theta used for the drag term. |

Input validation when `porous_drag = .true.`: Truchas must stop with a fatal error (non-zero exit status) if any of these hold:

- `drag_coef` is not given
- `drag_coef <= 0`
- `drag_implicitness < 0` or `drag_implicitness > 1`

The wording of the error messages is up to you. When `porous_drag` is false or absent, behaviour must be exactly as before: no drag.

Updating the FLOW namelist reference documentation (`doc/reference-manual/FLOW_Namelist/index.rst`) to describe the new keywords is appropriate but not graded. Adding a regression test is also welcome but not graded.

## How your work is graded

A hidden check that you cannot read will build the `truchas` executable from your tree in Release mode and run short serial (1-rank) simulations. The setup:

- A 20 × 1 × 1 channel driven by pressure: 60000 Pa at the x = 0 end and 0 at the x = 20 end.
- Free-slip side walls.
- A liquid with density 1000 and viscosity of order 1e-3, starting at rest. Some cells also contain a non-fluid "solid" material, initialized via a `plane` BODY, so the liquid fraction is uniform within each layer.
- `dt_constant = 2**-6`, `viscous_implicitness = 0.5`, with output at t = 1 and t = 2.

The check then does the following:

- It compares the cell x-velocity in uniformly mushy channels against the theta-recurrence above, for several combinations of `lambda` (e.g. 0.2, 0.5, 0.8), `mu`, `D0`, and `drag_implicitness` (0, 0.5, 1, and omitted, which means the default of 1). The relative tolerance is about 1e-5.
- It requires the transverse velocity components to stay zero, at round-off level.
- It checks a layered case with fully-solid, 50% liquid, and fully-liquid layers. Solid cells must stay at rest, mushy cells must follow the drag solution, and fully liquid cells must feel no drag.
- It checks that runs without `porous_drag` are unchanged (undamped acceleration).
- It checks that each invalid input listed above makes Truchas exit with an error.

## Environment notes

- There is **no internet access**.
- Configure/build/test with `/opt/truchas-tools/configure-truchas.sh Release`, `/opt/truchas-tools/build-truchas.sh [--target truchas_exe]`, and `/opt/truchas-tools/test-truchas.sh -R <regex>`. They use `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`, and `TRUCHAS_TPL_DIR`.
- The prebuilt third-party stack in this image is newer than this Truchas source expects, so building the tree as-is can fail for reasons unrelated to this task. The hidden check applies its own compatibility fixes for these issues before building, so you do not need to, and should not, rely on fixing them in your submission. If you want to build locally, these are the known issues:
  1. The Petaca `parameter_list` methods `name()` and `set_name()` are now `path()` and `set_path()` (affects `params%name()` / `plist%name()` calls and `re_patch_type.F90`).
  2. Default arguments to `parameter_list%get` must be passed as `default=` (`algebraic_turb_model_type.F90`).
  3. HYPRE must be initialized (`HYPRE_Initialize()`) before its objects are created (`src/truchas/solver/hypre_ext.c`).
  4. Chaco may be missing. A stub `libchaco.a` found via `CHACO_ROOT` is enough for serial runs.

  Keep any such compatibility edits separate from the feature itself.
