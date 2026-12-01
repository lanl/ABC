# Add advection of species concentration

Truchas can diffuse species concentrations (`PHYSICS` with `species_transport = T`,
`number_of_species = N`, solved by the diffusion solver), and it can advect
enthalpy with the fluid flow, but it does **not** advect species concentrations:
in flow-enabled runs the concentration fields stay put apart from diffusion (the
hook in the diffusion solver is only a commented-out stub). Your job is to add
passive advection of every species concentration by the fluid flow, plus the
input needed to drive it.

The Truchas source tree is in your working directory. There is **no internet
access**. Your work will be graded by a **hidden automated check that you cannot
read**; it is described below so you know exactly what must work.

## Required behaviour

### 1. Advection of concentrations (flow-enabled runs)

When `flow = T` and `species_transport = T`, each species concentration `c_k`
(k = 1..N) must be advected using a **first-order donor-cell (upwind) scheme
driven by the volume tracker's face flux volumes** — the same per-face, per-fluid
flux volumes over the time step that the existing enthalpy advection uses.

For each time step of size `h` and each (on-process) cell `j`:

- For each face `f` of cell `j`, let `F_f` be the **total** fluxed volume through
  that face over the step, i.e. the sum over all fluid materials of the volume
  tracker's flux volumes (positive = outflow from cell `j`, negative = inflow).
  If `F_f == 0`, the face contributes nothing.
- Donor concentration for the face:
  - outflow (`F_f > 0`): the concentration of cell `j` itself;
  - inflow (`F_f < 0`) through an interior face: the concentration of the
    neighbouring cell across that face;
  - inflow through a boundary face: the user-specified inflow concentration for
    that face (see §2), evaluated at the start-of-step time; if none was
    specified for that face, use the concentration of cell `j`.
- The advected change is `dc_j = - Σ_f F_f · c_donor,f` (an amount, i.e.
  concentration × volume).
- This is applied to the species equation as an **extra (explicit) source per
  unit volume per unit time**, `dc_j / (h · V_j)`, where `V_j` is the cell volume.
  Concentrations used are those at the start of the step (the current diffusion
  solver state), and the time used for evaluating inflow BC functions is the
  diffusion solver's last (start-of-step) time.

Each species is advected independently with its own inflow data. Behaviour of
pure-diffusion runs (no flow) must be unchanged.

A flow-enabled problem with `species_transport = T` but **no** heat transport
(`heat_transport` off) must run correctly; anything that currently assumes heat
transport whenever the diffusion solver is enabled (e.g. requesting face
temperatures for the flow solver) must only do so when heat transport is actually
active.

### 2. `FLOW_BC` namelist: inflow concentrations

For `FLOW_BC` namelists of `type = 'velocity'` or `type = 'pressure'`, add:

| Variable | Type | Meaning |
|---|---|---|
| `inflow_conc(k)` | real array, one entry per species | constant inflow concentration of species k on the BC's faces |
| `inflow_conc_func(k)` | character array, one entry per species | name of a `FUNCTION` giving the inflow concentration of species k; it may depend on time and position, `f(t, x, y, z)` (evaluated at face centres) |

Both default to "unspecified". Specifying both for the same species is a fatal
input error. Species with neither specified use the default described in §1
(the inflowing value equals the boundary cell's own concentration). Example:
`inflow_conc = 1.0, 3.0` for two species, or `inflow_conc_func = 'c-inflow'`.

### 3. `BODY` namelist: initial concentrations

Replace the old constant `phi` array of the `BODY` namelist with:

| Variable | Type | Meaning |
|---|---|---|
| `conc(k)` | real array, one entry per species | constant initial concentration of species k in the body |
| `conc_func(k)` | character array, one entry per species | name of a `FUNCTION` of position `(x, y, z)` giving the initial concentration of species k in the body |

For each species k = 1..`number_of_species` exactly one of `conc(k)` /
`conc_func(k)` must be given when species transport is enabled; both, neither, or
an unknown function name are fatal errors. The function is evaluated at the
**cell centroid**; a cell's initial concentration is the volume-fraction-weighted
average of the bodies' values in that cell (as was done for the old constant
values). Both keywords must be accepted by both passes that read `BODY` namelists.
The `phi` keyword is no longer part of `BODY`; update the existing test decks that
use it (`test/ds1`, `test/ds3`, `test/ds5`, `test/ds6`, `test/diffusion/mtc.inp`)
to use `conc` instead.

## How the hidden check grades

It builds your tree (Release) and runs, on 4 MPI ranks:

- The existing pure-diffusion regression tests `ds1`, `ds3`, `ds5`, `ds6` and
  `diffusion-mtc`, with their decks using `BODY ... conc = ...` (they must still
  match their existing golden data).
- Three passive advection–diffusion problems in a 1-D channel (x-direction,
  40×3×3 hex mesh, one inviscid fluid material, `flow = T`,
  `species_transport = T`, no heat transport, velocity inlet on the left face set
  and pressure outlet on the right, zero-flux `SPECIES_BC`s):
  1. one species, initial profile from `conc_func` (smooth tabular step), uniform
     flow whose direction reverses in time via a `velocity_func`, and
     `inflow_conc = 1.0` on the velocity BC;
  2. one species, `conc = 1.0` initially, steady flow, with a time-dependent
     inflow concentration given by `inflow_conc_func`;
  3. two species, initial profiles from `conc_func = 'f1', 'f2'`, steady flow,
     `inflow_conc = 1.0, 3.0`.

  The concentration output fields (`phi1`, `phi2` in the HDF5 output) are
  compared with reference solutions computed with the donor-cell scheme described
  above, using max-relative-error tolerances between 1e-5 and 2e-3. Implementing
  the scheme exactly as specified in §1 (total flux volume, upwind donor values,
  start-of-step concentrations and inflow-BC time, source = dc/(h·V)) is therefore
  required.

Internal names, module layout and log wording are up to you.
