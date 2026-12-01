# Apply 'slip' as the default flow boundary condition

You are working in a Truchas source tree from December 2018. Truchas is LANL's 3-D multiphysics code for casting and welding: incompressible flow with free surfaces, heat transfer, phase change, and so on. It is written mostly in modern Fortran. The repository root is your workspace, which is either `/workspace` or `/workspace/truchas`.

## The problem

In the incompressible flow solver (the newer `flow` physics, set up through `FLOW_BC` namelists), a boundary face gets a flow boundary condition only if a `FLOW_BC` namelist names its face set. Any boundary face that no `FLOW_BC` mentions gets no boundary data at all. The solver then treats such faces inconsistently. There is no pressure condition and no normal-velocity condition on them. Some runs give unphysical results. A closed domain with no `FLOW_BC` at all aborts during flow BC initialisation, because no pressure-Neumann face exists to pin the pressure.

## What to implement

**When the user does not specify a BC on a boundary face, 'slip' must be applied.**

The 'slip' (free-slip) condition already exists as a user option (`condition = 'slip'`). It means:
- a zero pressure-Neumann condition (zero normal pressure gradient), and
- a zero normal velocity condition.

Requirements:

1. After all user `FLOW_BC` namelists have been processed, find every boundary face that received no user-specified condition. Apply the slip condition to those faces: pressure-Neumann with value 0, and zero normal velocity.
   - A boundary face counts as **specified** if any user condition covers it with a pressure condition (`'pressure dirichlet'`, `'pressure neumann'`, `'no slip'`, `'slip'`, `'surface tension'`).
   - A face that is covered only by `'velocity dirichlet'` and has no pressure condition is an edge case. The hidden check does not test it. Users are expected to pair `'velocity dirichlet'` with `'pressure neumann'`, and the check's decks always do.
2. Faces the user did specify must behave exactly as before.
3. With a default slip BC, the run must be numerically equivalent to the same input deck with an explicit `FLOW_BC` of `condition = 'slip'` on those faces. "Equivalent" means equal cell-centred velocity and pressure fields, within roundoff.
4. The existing pressure-pinning logic must keep working when the default faces are included. When no pressure-Dirichlet face exists, the code chooses one process (the lowest rank that owns a pressure-Neumann face) to pin the pressure. A domain with no `FLOW_BC` namelists at all must now run.
5. It must work in parallel (MPI, 4 ranks). Each rank handles its own on-process boundary faces.
6. The setup builds the boundary-condition objects from the namelists and then finalises them. The default faces must be added only after that, so you will probably need a way to append another face group with a constant value to a boundary-face function object that is already finalised. All of its internal bookkeeping must stay consistent (face index list, value array, group offsets, per-group functions and hints) so that later `compute` calls work.
7. Optional, and not graded: update `test/pipe-flow/pipe-flow-1a.inp` so it relies on the default. That means removing (or commenting out) its explicit `'slip'` `FLOW_BC` on face set 4, the symmetry planes. You may also add an explicit `'pressure neumann'` `FLOW_BC` wherever a test deck uses `'velocity dirichlet'` on a face set without a pressure condition (`test/free-surf-flow/free-surf-flow-1.inp`, `free-surf-flow-2.inp`, `test/freezing-flow/freezing-flow-3.inp`).

You may choose the names, structure and location of any new procedures. Diagnostic output is up to you.

## How it will be graded

A hidden check that you cannot read grades the result. It builds the Truchas executable from your tree and runs several short simulations on 4 MPI ranks. It reads the final-time cell-centred velocity (`Z_VC`) and pressure (`Z_P`) from the `.h5` output. The cases are:

- **Pipe flow without the symmetry BC.** This is the `pipe-flow-1a` deck (mesh `test/pipe-flow/mesh1a.gen`) with no `FLOW_BC` on face set 4. The x-velocity must match U(y) = (1 − y²)/2 within 1.3e-3, and the y- and z-velocities must be below 5e-11. These are the tolerances of the existing `test/pipe-flow/test1a.py`.
- **Default versus explicit.** Several decks leave some boundary face sets unspecified. Examples:
  - the rotated pipe-flow deck `pipe-flow-1c` (`mesh1a-roty.gen`) without its symmetry BC;
  - an inviscid flow on `mesh1a.gen` with a velocity inlet plus pressure-Neumann on face set 1, pressure Dirichlet 0 on face set 3, and face sets 2 and 4 unspecified.

  Each deck is also run with an explicit `'slip'` `FLOW_BC` on the unspecified face sets. The two runs must give the same velocity and pressure fields, to a relative difference of about 1e-7.
- **Closed box with no FLOW_BC at all.** This is `mesh1a.gen` with no `FLOW_BC` namelists, viscous fluid (density 1) at rest, and `body_force_density = 0, -2, 0`. The run must complete to its final time. The velocity must stay at zero (|v| < 1e-8), and the pressure must be hydrostatic: a linear field with gradient (0, −2, 0).

## Building and running in this environment

There is **no internet access**.

You cannot configure this 2018 tree with `/opt/truchas-tools/configure-truchas.sh`. The tree has no `config/linux-gcc.cmake`, and it predates the installed HDF5, Exodus, HYPRE and petaca libraries and the Python 3 interpreter. Helper scripts have been installed that build and run it the way the grader does:

```
/tmp/truchas-legacy-tools/build-legacy-truchas.sh [SOURCE_DIR]   # prints the executable path; ~20 s clean, faster after
cd <dir with deck + mesh> && /tmp/truchas-legacy-tools/run-legacy-truchas.sh 4 deck.inp
```

The build script copies your tree to `/tmp/truchas-legacy/src`. It applies small compatibility edits to that copy only, then builds the `truchas_exe` target there. Your tree is not modified. Use `python3` with `h5py` and `numpy` to inspect `<deck>_output/<deck>.h5`; final fields are under `Simulations/MAIN/Series Data/Series N/{CENTROID,Z_VC,Z_P}`. The Python-2 ctest drivers under `test/` do not run here.

**Compiler caveat (gfortran 11).** Watch intrinsic assignment of derived-type arrays or variables that hold `class(...), allocatable` components, such as `type(scalar_func_box)`. For example, `a(:n) = b` or `box%f = f`. gfortran 11 can make shallow copies here, which leads to double frees or segfaults. The compatibility layer rewrites the two common idioms on `%farray`. Explicit `move_alloc` or `allocate(..., source=...)` is the safe pattern.
