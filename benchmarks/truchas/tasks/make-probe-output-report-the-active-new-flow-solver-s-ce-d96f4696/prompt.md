# Truchas: probe output reports wrong flow fields (velocity and pressure)

Truchas lets a user place point probes in the domain with the `&PROBE` input
namelist (`Probe_Name`, `Probe_Description`, `Probe_Coords`). For each probe,
Truchas finds the cell containing the probe point. At every probe output it
writes a time series of cell-centred quantities at that cell to the HDF5 output
file, including temperature, enthalpy, density, and the cell-centred velocity
vector (`VC`, 3 components) and pressure (`P`).

Truchas has two incompressible flow solvers:

- the **new flow solver**, which is enabled by `flow = .true.` in `&PHYSICS` and
  configured by `&FLOW`, `&FLOW_BC`, `&FLOW_VISCOUS_SOLVER`, and
  `&FLOW_PRESSURE_SOLVER`;
- the **legacy flow solver**, which is enabled by `legacy_flow = .true.` and
  configured by `&LEGACY_FLOW`, `&BC`, and so on.

## The bug

When the **new** flow solver is active, the probe `VC` and `P` series are wrong.
They never change from their initial values: they stay at zero on a cold start,
and at the restart-file values when a run starts from a restart file. Meanwhile
the flow solver's own cell-centred velocity and pressure evolve normally, and the
velocity and pressure fields written to the regular HDF5 field output are
correct. The legacy flow solver does not have this problem.

You can reproduce it with the `test/nat-conv` problem (`nat-conv.inp`, new flow
solver, buoyancy-driven cavity), for example by running it from a cold start with
a short `&OUTPUTS` schedule. The probes `VhMax` and `VvMax` report `VC = 0` and
`P = 0` throughout, even though the velocity field in the output grows.

## What is required

Fix Truchas so that probe output uses the correct flow fields:

1. **New flow solver active** (`flow = .true.`): at every probe output, the
   probe's `VC` series (all three components, in x, y, z order) and `P` series
   must equal the new flow solver's current cell-centred velocity and pressure
   in the probe's cell. These are the same values Truchas writes to the HDF5
   field output (the cell velocity and cell pressure fields) at the same cycle.
   They must agree to round-off. This must hold both for cold starts and for
   runs that start from a restart file, and for parallel runs (e.g. 2 or 4 MPI
   ranks).
2. **Legacy flow solver active** (`legacy_flow = .true.`): behaviour must not
   change. Probe `VC`/`P` must continue to equal the legacy solver's cell-centred
   velocity and pressure.
3. **No flow at all** (e.g. heat transfer only): probe output must still work as
   before. All the other probe quantities (temperature, enthalpy, etc.) must be
   unaffected in every case, and the run must not crash.

How you implement this is up to you. The probe output format (dataset names,
attributes, column layout) must stay as it is.

## Environment notes

- There is **no internet access**.
- Your work will be graded by a **hidden check that you cannot read**. It builds
  Truchas from your tree and runs short simulations, based on the decks in
  `test/nat-conv` and `test/nat-conv-old`, with the new flow solver (cold start
  and restart), with the legacy flow solver, and with heat transfer only. It
  compares the probe series in the HDF5 output against the corresponding
  cell-centred output fields.
- Build: `/opt/truchas-tools/configure-truchas.sh Release`, then
  `/opt/truchas-tools/build-truchas.sh` (extra arguments go to `cmake --build`,
  e.g. `--target truchas_exe`). If the first build stops on a missing
  `pgslib_module.mod`, build `--target pgslib_fe` first and then rebuild. The
  executable is `$TRUCHAS_BUILD_DIR/src/truchas/t-*`.
- The environment setup step may already have made small toolchain-compatibility
  changes to the tree so it builds with this container's compilers and
  libraries (e.g. `config/linux-gcc.cmake`). They are unrelated to this bug,
  and the hidden check applies its own equivalent changes before it builds.
  The ctest Python regression harness cannot run here because `scipy` is
  unavailable. Instead,
  run Truchas directly, e.g.
  `mpirun --allow-run-as-root --oversubscribe -np 2 <exe> [-r:restart.bin] deck.inp`.
  Then inspect `<deck>_output/<deck>.h5` with `h5py`, which is available.
