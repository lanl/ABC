# Refactor species source input: add a `SPECIES_SOURCE` namelist

The Truchas source tree is the one `TRUCHAS_SOURCE_DIR` points to (normally `/workspace/truchas`). There is **no internet access**. A **hidden check you cannot see** will grade your work by building Truchas and running simulations.

## Background

Truchas's species advection-diffusion model (enabled with `species_transport = T` and `number_of_species = N` in `&PHYSICS`) solves, for each species component `j = 1..N`,

    dC_j/dt = div( D_j grad C_j ) + q_j

Right now the only way to give a volumetric source `q_j` is the generic `DS_SOURCE` namelist (with `equation = 'concentration<j>'`). Thermal sources, by contrast, already go through a dedicated `THERMAL_SOURCE` namelist whose data is stored in a parameter list and turned into a cell-based mesh function by a source factory, which the heat-transfer model then evaluates in its residual.

Refactor the internal handling of species sources to mirror the procedure used for thermal sources, and move the species source input into a new `SPECIES_SOURCE` namelist. (Leaving the old `DS_SOURCE` path working is fine; it is not tested.)

## Required input: `SPECIES_SOURCE` namelist

Any number of `&SPECIES_SOURCE` namelists may appear in the input file (zero is allowed, meaning no external species sources). Each one specifies a source for one species component over a set of cells:

| Variable | Type | Meaning |
|---|---|---|
| `comp_id` | integer | Species component the source applies to. **Optional, default 1.** Must satisfy `1 <= comp_id <= number_of_species`. |
| `cell_set_ids` | integer array (up to 100) | Cell set IDs (mesh element block IDs) where the source applies. **Required.** |
| `source` | real | Constant source value `q`. |
| `source_func` | string (up to 32 chars) | Name of a `&FUNCTION` giving `q(t, x, y, z)` (function arguments are time then the cell coordinates). |

Exactly one of `source` / `source_func` must be given.

Semantics:
- `q` is the volumetric rate of production of the concentration: concentration per unit time, entering the equation above with a **positive** sign (a positive source increases the concentration). It applies only to the specified component.
- Function sources are evaluated at the current time and at the **cell centroid** (the average of the cell's node coordinates) for each cell.
- Several `SPECIES_SOURCE` namelists may target the same component on different (disjoint) cell sets, and different components independently. Cells not covered by any namelist for a component have zero source for that component. Components with no `SPECIES_SOURCE` namelist have no source.
- A run with `SPECIES_SOURCE` must work in parallel (the check uses 4 MPI ranks).

Input errors — each must cause Truchas to stop with a fatal error (non-zero exit, simulation not run). Wording of the message is up to you:
- `comp_id` < 1 or > `number_of_species`;
- both `source` and `source_func` specified;
- neither `source` nor `source_func` specified;
- `cell_set_ids` not specified.

## Also required: rename `SPECIES_BC`'s `COMP` to `COMP_ID`

For consistency, the `SPECIES_BC` namelist variable that selects the species component must be renamed from `comp` to `comp_id` (same meaning: optional, default 1, must be > 0). Update every input deck in `test/` that uses `comp` in a `SPECIES_BC` namelist (e.g. `test/ds3`, `test/ds5`, `test/ds6`, `test/diffusion/mtc.inp`, `test/scalar-adv-diff`) so the existing regression tests (`ds3`, `ds5`, `ds6`, `diffusion-mtc`, etc.) still pass. Decks will use `comp_id` in `SPECIES_BC`.

## How it will be checked

The hidden check builds Truchas (Release) and runs input decks that use `SPECIES_SOURCE` and `SPECIES_BC ... comp_id`, then compares the output concentration fields `phi1`, `phi2`, ... at the final time against analytic solutions. Example of the kind of problem used: on the unit square `[0,1]x[0,1]x[0,0.1]` mesh, two components with `D = 1`,

- `c1 = 1 + 4 t x (1-x)` with Dirichlet `c1 = 1` on `x = 0,1`, zero flux elsewhere, source `q1 = 4x(1-x) + 8t` (via a polynomial `FUNCTION` in `source_func`);
- `c2 = 2 + t^3 (x + y)` with Dirichlet data from the exact solution on the `x,y = const` faces, zero flux on `z` faces, source `q2 = 3 t^2 (x + y)`;

compared at `t = 1` with max relative error tolerances of 1e-2 (c1) and 1e-4 (c2). Other checks use negligible diffusivity with constant and function sources on separate mesh blocks, a defaulted `comp_id`, and a component with no source (which must stay at its initial value). The invalid inputs listed above are also run and must abort. Finally the existing `ds3`, `ds5`, `ds6` and `diffusion-mtc` ctest tests must pass.

Adding your own regression test for the new namelist is encouraged but not required.

## Building and testing

- Configure: `/opt/truchas-tools/configure-truchas.sh Release`
- Build: `/opt/truchas-tools/build-truchas.sh`
- Tests: `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (forwards to ctest)

These use `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR` (default `/tmp/truchas-build`), etc. A full build takes seconds.
