# Truchas: volume tracking corrupts material state when solid materials are present

You are working in a Truchas source tree from 2018: the 3-D multiphysics code for casting and welding from Los Alamos National Laboratory, written mostly in modern Fortran. There is **no internet access**. Your work will be graded by a **hidden automated check that you cannot read**. It is described below.

## Background

The "new" flow solver (`&FLOW_DRIVER new_driver = .true. /`, `&PHYSICS fluid_flow = .false.`) uses the new geometric volume tracker. It is turned on with `&VOLUMETRACKING active = .true. /`. A thin driver layer connects that tracker to the rest of Truchas, which still keeps material volume fractions in the legacy `Matl` structure. Each cycle the driver does three things:

1. Reads the current volume fractions of all materials out of `Matl`.
2. Gives the tracker only the **fluid** materials plus void, together with the summed volume fraction of the non-fluid materials. A fluid is a material whose phase has a `viscosity` property.
3. Writes the advected fluid/void volume fractions back into `Matl`.

The tracker numbers fluids in its own compact order: fluids first, then void. That is not the user's material numbering. The legacy routines that read and write `Matl` work with a full array dimensioned `(number of materials, number of on-process cells)` and indexed by **material id**.

## The bug (Truchas issue #196)

The volume tracker works when every material is a fluid or void. Once the problem also contains a non-fluid material (a solid, i.e. a phase with no `viscosity`), the write-back in step 3 is wrong. The array that gets handed to the legacy setter does not fit its interface: the number of rows, the order of the rows, and the cell range are all off. As a result:

- solid volume fractions get overwritten or scrambled;
- fluid volume fractions end up in the wrong material slots;
- memory is read out of bounds.

Typical symptoms in the first cycle are garbage or NaN volume fractions, or fatal errors such as `FLUX_RENORM: cannot reassign face flux to any other material` or `rho bounds not set`. Which one appears depends on how the materials are numbered.

## What you must do

Fix the volume-tracking driver so that a simulation with any mix of fluid, void and solid materials keeps `Matl` consistent. Specifically:

- **Write-back.** After each update, every fluid and void material's new volume fraction goes into **its own material-id slot** in `Matl`. This applies to on-process cells only. Volume fractions of materials the tracker does not advect (the solids) keep their current values in `Matl`.
- **Read path.** Keep the read side correct as well:
  - the fluid/void volume fractions given to the tracker come from the right material ids;
  - their ghost-cell values are refreshed with parallel communication;
  - the summed solid volume fraction is computed correctly.

  Any arrays you use must be sized to match the legacy `(nmat, ncells-on-process)` interface.
- **No regressions.** Fluid-only and fluid/void problems must behave as before.
- The result must not depend on how materials are numbered, and must be the same in serial and in parallel (to normal floating-point round-off).

You may restructure the driver code however you like. Do not change the input-deck syntax, and do not change the HDF5 output layout.

## How the fix is graded

The hidden check copies your tree to a scratch directory and applies some toolchain-compatibility shims. These deal with the newer HDF5, Exodus, petaca, hypre and Python in the image, and none of them touches volume tracking. It then builds the `truchas` executable and runs a small problem with these settings:

- **Mesh:** `test/advection/mesh2a.gen`, which is 31×31×1 unit cells (961 cells).
- **Advection:** `&PHYSICS vof_advection = .true.`, with a prescribed uniform velocity `&ADVECTION_VELOCITY velocity_constant = 6.0, 0.0, 0.0 /`.
- **Time stepping:** constant `dt = 0.0625` to `t = 1.0`, with `&VOLUMETRACKING active = t, subcycles = 2 /`.
- **Volume fractions:** initialized with `&INTERFACES vof_method = 'divide'`.
- **Materials:**
  - a **solid** (no viscosity) that fills a slab making up 1/4 of every cell's volume, for a total solid volume of 240.25;
  - a background fluid, `water`;
  - either a second fluid (`oil`) or void (`density = 0.0`) behind an oblique planar interface.
- **Material numbering:** the case is run several times with the materials numbered in different orders. The solid's id is placed first, in the middle, and last.
- **Ranks:** both 1 and 2 MPI ranks.

From the `VOF` cell field in the output `.h5` file, at the initial output (t = 0) and the final output (t = 1), the check requires all of the following:

1. Every run finishes normally (exit status 0) and writes the t = 1 output.
2. All final volume fractions are finite and lie in [0, 1], within 1e-10.
3. In every cell, the solid's volume fraction at t = 1 equals its value at t = 0, within 1e-10. The initial solid volume is 240.25.
4. In every cell, the volume fractions of all materials sum to 1, within 1e-8.
5. Total fluid + void volume is conserved, with relative error below 1e-6.
6. The second fluid or void region has actually been advected: its total volume changes by roughly 180–190 cell volumes. The check accepts anything strictly between 100 and 300.
7. For a given rank count, the final per-material fields (matched by material name) are identical under every numbering, within 1e-8.

## Building in this container

The stock `/opt/truchas-tools/configure-truchas.sh` cannot configure this 2018 tree against the image's library stack. The environment provides a helper that does the same job as the grader:

```
/opt/truchas-tools/legacy-build.sh <truchas-source-dir> <scratch-workdir>
```

If `/opt` was not writable at setup, the helper is at `$HOME/bin/legacy-build.sh` instead. It copies the source into `<scratch-workdir>/src`, applies the compatibility shims, and builds the executable. The last line it prints is the executable's path. Run problems with, for example, `mpirun -np 1 <exe> deck.inp`. The ctest regression suite is not wired up in this environment. You can read the HDF5 output with `/opt/truchas-tpl/bin/h5dump` and `h5ls`. The `h5py` Python module is not installed, but `numpy` is.
