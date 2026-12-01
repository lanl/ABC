# Add specification of inflow material temperature (Truchas issue #256)

You are working in a Truchas source tree (3-D multiphysics casting/welding code, modern Fortran, CMake). Truchas can already introduce material through a boundary: a `FLOW_BC` namelist with `condition = 'velocity'` or `'pressure'` can carry `inflow_material = <material number>`, which sets *which* material enters through inflow faces of that boundary (see the existing `test/inflow-bc/inflow-bc-1.inp`).

When heat transport is also enabled, nothing lets the user say what **temperature** that incoming material has. The enthalpy advection used by the heat transport ("diffusion solver") currently gives material crossing a domain-boundary face the temperature of the cell it enters. That is wrong when, for example, hot fluid is poured into a cold or empty (void) mold. Your job is to add a way to specify the inflow temperature and make heat advection use it.

## Required behaviour

1. **New input keyword.** The `FLOW_BC` namelist gets an optional real scalar `inflow_temperature`.
   - It has meaning only for `condition = 'velocity'` and `condition = 'pressure'` boundaries, the same as `inflow_material`. It may be given alongside `inflow_material` or without it.
   - If it is not given, there is no default value, and behaviour stays exactly as it is now (see item 3).
   - A deck that uses `inflow_temperature` must run normally. On the current tree it fails because the namelist reader does not know the variable.

2. **Heat advection uses it.** With flow and heat transport both enabled, consider each face of a cell during enthalpy advection:
   - If a nonzero volume of material enters the cell through a face that lies on the domain boundary, and that face belongs to one of the face sets of a `FLOW_BC` that gave `inflow_temperature`, the incoming material has the prescribed temperature. Its advected enthalpy is computed at that temperature.
   - This must work for both heat-transport solvers that use the enthalpy advector: the HTSD solver (fluid-only problems) and the FHT solver (used when void is present, e.g. a void-filled domain with a `'background'` void material). It must also work in parallel runs (the tests use 4 MPI ranks).
   - In the variant of advection that also tracks per-cell min/max temperature bounds of the advected parcels (used by the FHT solver), the prescribed inflow temperature must be included in those bounds, just as a neighbour cell's temperature is for interior inflow faces.
   - Outflow and inflow must be told apart correctly. A face counts as outflow only if some material's flux volume through it is strictly positive. It counts as inflow only if some flux volume is strictly negative. A face with zero flux volume is neither.
   - A boundary face where material flows **out** is not affected by `inflow_temperature`, even if that boundary specified one.

3. **Fallback.** A boundary inflow face with no prescribed temperature keeps the current behaviour: the incoming material takes the temperature of the receiving cell.

4. **Errors.** Any error that comes up while setting up the inflow-temperature data when the enthalpy advector is initialized must be reported as a fatal error. It must not be silently ignored.

How you plumb the value from the flow BC input into the heat-transport advector, and how you store and look up per-face temperatures, is up to you.

## How it will be checked

A hidden check (you cannot read it) builds your tree and runs several small input decks on 4 MPI ranks. They use the mesh `test/inflow-bc/mesh1.g`: a 3×4×4 hex mesh of [-0.375,0.375]×[-0.5,0.5]×[-0.5,0.5], with side set 1 = left face x=-0.375, side set 2 = right face x=0.375, side set 3 = the four lateral faces. All decks are inviscid with flux (adiabatic) heat BCs on every side set, and unit density and heat capacity. The prescribed inflow temperatures in the checks are whole numbers. The check reads the last output time step of `Z_TEMP` (and `VOF`, where void is present) from the `.h5` output:

- **FHT, void-filled pipe:** like `inflow-bc-1.inp`, but with heat transport on. The domain starts entirely void at temperature 0. Water enters through set 1 via a velocity BC `(0.25,0,0)` with `inflow_material = 1` and `inflow_temperature = 4.0`. At t = 1.5, every cell with fluid volume fraction > 0 must have temperature 4.0 within 1e-10.
- **HTSD, flushed pipe:** the domain starts full of fluid at T = 1, moving at `(0.25,0,0)`. There is a velocity inlet on set 1 with `inflow_temperature = 3.0` and a pressure outlet (0) on set 2. At t = 20, every cell must have T = 3 within 1e-4.
- **HTSD, pressure-driven inlet:** same as above but with fluid initially at rest. Set 1 is a `'pressure'` BC with `data_constant = 0.1` and `inflow_temperature = 3.0`; set 2 is a pressure 0 outlet. At t = 8, every cell must have T = 3 within 1e-4.
- **Fallback:** the flushed-pipe problem with no `inflow_temperature`. The temperature must stay at 1 everywhere (within 1e-8).
- **Outflow boundary ignored:** the flushed-pipe problem with `inflow_temperature = 3.0` on the inlet, plus `inflow_temperature = 7.0` on the outflow-only pressure boundary (set 2). The result must still be T = 3 everywhere within 1e-4.

Existing behaviour, such as inflow-material placement as in `inflow-bc-1`, must not regress. It is also a good idea to add regression decks for the new capability under `test/inflow-bc/`.

## Building and running in this container

This tree is from 2019 and does not configure as-is against the container's newer compiler and libraries. A helper has been installed at `/opt/truchas-compat/prepare-build.sh`, or `$HOME/truchas-compat/prepare-build.sh` if `/opt` was not writable:

```
/opt/truchas-compat/prepare-build.sh <your source tree> <scratch dir>
```

It copies your tree to `<scratch dir>/src` and applies compatibility-only fixes there; your tree is never modified. It then configures and builds the `truchas_exe` target and prints the executable path on its last line. The hidden check builds your tree the same way. You can then run, for example:

```
cd <case dir with deck and mesh1.g>
mpirun --oversubscribe -np 4 <exe> deck.inp
```

Add `--allow-run-as-root` if you are root. Output goes to `deck_output/deck.h5` (HDF5; `h5py` and `numpy` are available to Python 3). The datasets are under `Simulations/MAIN/Series Data/Series N/` (`Z_TEMP`, `VOF`, ...). The existing Python test drivers are Python 2 / SWIG based and do not run here; you do not need them.

## Constraints

- No internet access is available.
- Your solution will be graded by a hidden check you cannot read, as described above.
