# Add temperature-dependence to the species mass transfer coefficient function

## Background

Truchas's species (solute) diffusion solver supports two mass-transfer-coefficient
(MTC) conditions, both configured through the `SPECIES_BC` namelist:

- `type = 'mtc'` — an external boundary condition with flux
  `k_j (phi_j - phi_inf,j)` on the boundary, where the ambient concentration is
  given by `ambient_conc` or `ambient_conc_func`.
- `type = 'interface-mtc'` — an internal interface condition (on mesh
  interfaces declared with `interface_side_sets` in `MESH`) with flux
  `k_j [phi_j]`, where `[phi_j]` is the jump of `phi_j` across the interface.

The coefficient `k_j` is given either as a constant (`mtc`) or by a function
(`mtc_func`, the name of a `FUNCTION` namelist). Currently `mtc_func` is evaluated
as a function of `(t, x, y, z)` for the external condition and of
`(phi_j, t, x, y, z)` for the interface condition. There is no way to make the
coefficient depend on temperature, which is needed for coupled heat/species
problems.

## What to implement

Change the contract of `SPECIES_BC`'s `mtc_func` so that, for **both** the
`'mtc'` boundary condition and the `'interface-mtc'` interface condition, the
function is evaluated as a function of the six variables

    (T, phi_j, t, x, y, z)

in exactly that order (variable 1 is temperature, variable 2 is the species-j
concentration, variable 3 is time, variables 4–6 are the coordinates of the
face centroid). Specifically:

- **External `'mtc'` condition:** `T` and `phi_j` are the temperature and
  species-j concentration on the boundary face.
- **Internal `'interface-mtc'` condition:** `T` and `phi_j` are each taken to be
  the **maximum** of the values on the two sides of the interface (as `phi_j`
  already is today).
- **Heat transfer not active** (`PHYSICS` `heat_transport = .false.`): `T` is
  taken to be `0`.
- The constant `mtc` input, the `ambient_conc` / `ambient_conc_func` inputs
  (`ambient_conc_func` remains a function of `(t, x, y, z)`), the flux formulas
  above, and all other `SPECIES_BC` types are unchanged. Behaviour of existing
  inputs that use a constant `mtc` must be preserved exactly (the existing
  `diffusion-mtc` regression test must continue to pass).
- The solver must still converge normally: the species preconditioner must keep
  assembling the derivative of the MTC fluxes with respect to concentration
  (including the existing contribution from the interface coefficient's own
  dependence on `phi_j`) using the new evaluation. Coupling of the HT/SD
  Jacobian through the coefficient's temperature dependence is **not** required.
- Update the `mtc_func` entry of the SPECIES_BC reference manual
  (`doc/reference-manual/SPECIES_BC_Namelist/index.rst`) to describe the new
  contract.

A `FUNCTION` that uses fewer variables than six works as usual (trailing
variables are ignored), so e.g. a polynomial in variable 1 only is a pure
function of `T`.

## How it will be judged

A hidden check that you cannot read will build your tree and run short
species-diffusion simulations (MPI, a few ranks) on the existing
`test/diffusion` two-block mesh, with heat transport on and off, using
`mtc_func` polynomials in `T`, `phi_j`, `t`, and the coordinates. Within each
block the temperature is uniform and stays constant. The final `phi1` field is
compared (max relative difference ≤ 1e-5) against runs that use the equivalent
constant `mtc` values implied by the contract above, and against a reference
solution of the full six-variable case. It also runs the existing
`diffusion-mtc` ctest.

## Constraints

- No internet access is available.
- Build with the provided scripts, e.g.
  `/opt/truchas-tools/configure-truchas.sh Release`, then
  `/opt/truchas-tools/build-truchas.sh`, and run tests with
  `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
