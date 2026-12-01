# Fix the initial face velocity computation in the new flow solver

You are working in a Truchas source tree (a 3-D multiphysics casting/welding code from LANL, mostly modern Fortran). The tree is checked out in your working directory.

## Background

The new incompressible-flow solver (`src/truchas/flow/`) stores two velocity fields:

- a cell-centred velocity vector per cell, and
- a **face-normal velocity** per mesh face (a scalar velocity, in units of velocity, giving the component of the fluid velocity along the face's unit normal, oriented in the mesh's face-normal direction). The rest of the solver (the projection, the prediction/advection terms, the Courant time-step limit, restart I/O, and the `Face_Vel` field written to the HDF5 output) treats it this way.

When a simulation **starts** (not a restart), the solver takes the user's initial cell-centred velocity (from the `BODY` namelist `velocity`) and derives the initial face-normal velocities from it: for each face it averages the velocities of the cells on each side (or takes the single adjacent cell's velocity on a boundary face) and projects that average onto the face normal.

## The bug

That initial face-velocity computation is wrong: the initial face-normal velocities come out with the wrong magnitude and do not agree with the convention used by the rest of the solver. Note the geometry convention the unstructured mesh uses for face normals. On a mesh whose faces are not unit area, the initial `Face_Vel` written at t = 0 is visibly wrong (on the diverging-duct test meshes it is off by roughly three orders of magnitude).

## Required behaviour

After your fix, for a simulation started with a **spatially uniform** initial velocity **u** (the case this averaging is meant to handle), the initial face-normal velocity on each face *f* must equal

    vel_fn(f) = u · n̂_f

where n̂_f is the **unit** normal of face *f*, using the same orientation as the mesh's face normals. Equivalently, if **A**_f is the oriented face-area vector (magnitude = face area), then vel_fn(f) = (**A**_f · **u**) / |**A**_f|. In the HDF5 output this means that, in the t = 0 output series, every entry of `Face_Vel` (the cell-based outward fluxing velocity on each cell side) equals **u** · n̂ for that cell side's outward unit normal, to round-off accuracy (relative error ≲ 1e-8). This must hold:

- for any uniform initial velocity direction (not only along a coordinate axis),
- on meshes whose faces are not axis-aligned or not unit area,
- in both serial and multi-process (MPI) runs.

The solver's later time evolution must continue to work, i.e. face velocities remain physical, O(|**u**|) values throughout the run. Make the fix in the solver's initial-state computation itself: do not rescale only the output, and do not change the mesh geometry data or the semantics of the face-normal velocity elsewhere. Restart behaviour and the prescribed-flow (advection-only) initialization are already correct and must not be changed.

A convenient reproducer is the existing deck `test/diverging-duct/diverging-duct-1a.inp` (inviscid radial flow through an annular sector, initial velocity `1, 0, 0`). Look at the `Face_Vel` dataset of the first output series in the produced `.h5` file.

## Notes on building and running

- Build with the provided helpers: `/opt/truchas-tools/configure-truchas.sh Release`, then `/opt/truchas-tools/build-truchas.sh` (extra arguments go to `cmake --build`, e.g. `--target truchas_exe`). Environment variables `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`, `TRUCHAS_TPL_DIR` control the locations.
- This tree dates from 2018 and may not configure or build cleanly against the toolchain and third-party libraries in this container (newer HDF5/HYPRE/Exodus/gfortran; no SWIG or Python development headers; no `config/linux-gcc.cmake`). You may work around that locally however you like in order to test, but the grader applies its own compatibility shims to build-plumbing and unrelated modules. **Keep your actual change focused on the flow solver's physics code.** Don't depend on build-system edits, and don't restructure unrelated files.
- `python3` with `numpy` and `h5py` is available for inspecting HDF5 output. The Truchas Python test harness (`test/*/test*.py`) is Python 2 and will not run here.

## Constraints

- You have **no internet access**.
- Your solution will be graded by a **hidden automated check** that you cannot read. The check builds your tree, runs short flow simulations with uniform initial velocities on non-unit-area meshes (serial and parallel), and compares the initial face-normal velocities against the exact unit-normal projection described above.
