# Fix the dT/dt output in Truchas

The Truchas source tree is in your workspace. Truchas is a 3-D multiphysics code (Fortran 2008, CMake + Ninja) from Los Alamos National Laboratory.

## The problem

When heat transfer is on (`&PHYSICS heat_transport = .true.`), every output time in the HDF5 output file (`<deck>_output/<deck>.h5`, group `Simulations/MAIN/Series Data/Series N`) contains a cell field called **`dTdt`** (its visualization name is `dT/dt`). It is meant to be the time rate of change of the cell temperature over the cycle just completed:

    dTdt = (T_end - T_start) / dt

- `T_end` is the cell temperature at the end of the cycle. This is the value written as `Z_TEMP` in the same output series.
- `T_start` is the cell temperature at the beginning of that same cycle, before the heat-transfer/diffusion solver advanced it.
- `dt` is the step size of that cycle. With a constant time step this is the series attribute `time step`.

In practice the field is **identically zero** at every output time, even when the temperature is changing quickly. The cause is that the saved "old" temperature has already been overwritten with the new temperature by the time the output for the cycle is written. Fix this bug (commit subject: "Fix dT/dt output").

## Requirements

1. At every output time after the first cycle, `dTdt` must equal `(T_end - T_start)/dt` for the cycle that ends at that output. Here `T_start` is the temperature at the start of that cycle. That is the previous cycle's end-of-cycle temperature, or the initial temperature for cycle 1. The match must hold cell by cell and to round-off accuracy.
   - Example: in a constant-time-step run with output every cycle, the `dTdt` written at cycle *n* must equal `(Z_TEMP(cycle n) - Z_TEMP(cycle n-1)) / dt`, to roughly 1e-6 relative to the largest rate.
2. The initial output (cycle 0, before any step is taken) must still give `dTdt = 0`.
3. **The physics must not change.** Temperature, enthalpy and every other computed field must be bit-for-bit (or at least to ~1e-6 relative) what the current code produces. Only the `dTdt` diagnostic may change.
4. Keep the existing output contract: field name `dTdt`, a cell field in each output series, in K/s (temperature units per time unit of the deck).

Change the code so the right temperature snapshot is available when output is written. Do not post-process the HDF5 file instead.

## Building and running in this environment

- Configure with `/opt/truchas-tools/configure-truchas.sh Release`, then build with `/opt/truchas-tools/build-truchas.sh` (add `--target truchas_exe` to build only the executable). The build directory is `$TRUCHAS_BUILD_DIR`, and `TRUCHAS_SOURCE_DIR` must point at the tree you are editing. The executable is `$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu`. Run it with something like `mpiexec -n 1 <exe> -o:outdir deck.inp`. The `h5py` and `numpy` Python modules are available for inspecting output.
- The third-party libraries in the image are newer than this source tree expects, so some files that have nothing to do with this task fail to compile:
  - `params%name()` / `plist%name()` on a `parameter_list` (the newer Petaca API uses `%path()`)
  - `params%set_name(...)` (now `%set_path`)
  - two positional `default` arguments to `params%get` in `flow/algebraic_turb_model_type.F90` (they must be passed as `default=`)

  You may patch these locally so you can build. The grader applies equivalent compatibility fixes on its own, so they are not part of the task and are neither required nor penalized.
- On 1 rank, the `hypre_amg` preconditioner may abort in this environment. Use `nlk_preconditioner = 'ssor'` in any test decks you write.

## Grading

You have **no internet access**. Your work will be graded by a **hidden automated check** that you cannot read. The check:

1. builds your tree;
2. runs a short serial 1-D transient conduction deck with a constant time step and output every cycle;
3. compares the `dTdt` field in the HDF5 output against the finite-difference definition above, and the temperatures against reference values from the unmodified physics.
