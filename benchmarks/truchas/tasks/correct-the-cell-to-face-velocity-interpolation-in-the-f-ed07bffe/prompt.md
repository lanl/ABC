# Fix the interpolation of face velocities when void is present (Truchas flow)

## Background

Truchas has two incompressible-flow implementations. This task is about the
**new flow solver**, the one set up by the `FLOW`, `FLOW_BC` and
`FLOW_PRESSURE_SOLVER` namelists, with its sources under `src/truchas/flow/`.
The legacy solver under `src/truchas/physics/fluid_flow/` is out of scope.

The new solver uses a projection method. Each step builds a predicted
cell-centred velocity. That velocity is then interpolated from cells to faces
to give a normal velocity on each face, and the face velocities are projected
to be divergence-free. Cells and faces are classified by material content.
Cells can be fluid ("regular"), solid, or void (density 0). Faces get a
matching type, including a type for faces that separate a fluid cell from a
void cell. A void cell acts as a zero-pressure (Dirichlet) region for the
pressure solve.

## The bug

When void is present, the cell-to-face interpolation of the predicted velocity
gives wrong normal velocities on **fluid/void interface faces** (interior faces
with a fluid cell on one side and a void cell on the other). The void cell's
velocity has no physical meaning, but it still enters the interpolated face
value. The free-surface fill and drain problems in `test/free-surf-flow/`
should reproduce their exact solution. Instead they develop spurious pressure
and velocity errors of order 0.1 to 1. This is why the ctest entries
`free-surf-flow-1` and `free-surf-flow-2` in `test/CMakeLists.txt` currently
carry the `NOT_WORKING` label.

## What you must do

Correct the face-velocity construction in the new flow solver's projection so
that, on every interior face whose two neighbours are one fluid (regular) cell
and one void cell:

- the face normal velocity comes **only from the fluid cell's** predicted
  cell-centred velocity, projected onto that face's unit normal, i.e.
  `u_f = v_fluid · n̂_f`;
- the void cell's velocity contributes nothing.

Keep the existing behaviour everywhere else:

- faces between two fluid cells;
- faces involving solid cells;
- faces between two void cells;
- boundary faces, including the velocity-Dirichlet and zero-normal (slip/no-slip)
  boundary handling.

Problems without void must give the same results as before.

You may also re-enable the two tests in `test/CMakeLists.txt` by dropping their
`NOT_WORKING` label, and adjust the decks or Python drivers if you want. That
is optional, and grading does not use your copies of those files.

## Required observable result (what is graded)

The grader builds your tree and runs the Truchas executable on 4 MPI ranks. It
reads the HDF5 output (`<deck>_output/<deck>.h5`) and checks cell fields. Every
output time in the run is checked (t = 0, about 2, and 4).

The grader uses **its own copies** of `test/free-surf-flow/free-surf-flow-1.inp`
and `-2.inp`, with the same mesh (`mesh2.g`). They are identical to the decks in
the tree except that the `FLOW_PRESSURE_SOLVER` namelist has `rel_tol = 0.0`,
`abs_tol = 1.0e-14`, `max_ds_iter = 200`, `max_amg_iter = 50` and
`krylov_method = "cg"`. Neither tolerances nor solver settings can be tuned
from your side.

**free-surf-flow-1 (filling).** A 5×1 pipe, x in [-2.5, 2.5], is void except
for fluid on the left. The inlet velocity is 1 and the initial fluid velocity
is 1. The interface is at `x = -2 + t`. At every output time:

- VOF, the fluid volume fraction at cell centroid `x`, must match 1 for
  `x < p-0.1`, 0 for `x > p+0.1`, and `5*(p-(x-0.1))` in between, where
  `p = -2 + t`. Allowed error: 1e-6.
- `max |P| <= 1e-8` over all cells.
- x-velocity: `|u - 1| <= 1e-9` in every cell with VOF > 0, and `|u| <= 1e-9`
  in pure-void cells.
- y- and z-velocity: `|v|, |w| <= 1e-9` everywhere.

**free-surf-flow-2 (draining).** The same problem mirrored. The fluid velocity
is -1 and the interface is at `p = 2 - t`. The same checks apply, with -1 in
place of 1 for the x-velocity in cells containing fluid.

**No-regression checks.** These use the in-tree decks and meshes as they are,
and must still hold (they hold before the fix):

- `test/hydrostatic/hydrostatic-4a`: fluid/void at rest under gravity.
  - `max |P - P_exact| <= 1e-9`, where `P_exact = -2y` for `y < 0` and 0
    otherwise.
  - `max |V| <= 1e-11`.
- `test/hydrostatic/hydrostatic-6a`: fluid/void with mixed cells.
  - `||P - P_exact||_2 / ncell <= 1e-2`, where `P_exact = -2y + 1` for
    `y < 0.5` and 0 otherwise.
  - `max |V| <= 1e-11`.
- `test/inviscid-pipe-flow/inviscid-pipe-flow-1a`: no void.
  - x-velocity equals `2t` within 1e-10.
  - y- and z-velocity are at most 1e-11.

## Building and running in this container

This 2018 checkout does not configure as-is with the container's newer
toolchain and third-party libraries. There is no `config/linux-gcc.cmake`, no
Python development headers and no SWIG, and there are newer HDF5, HYPRE and
gfortran versions. The environment provides a helper that copies a source tree
to a scratch directory and builds it there. It applies build-compatibility
tweaks to the copy only, so your tree is never modified:

```
truchas-scratch-build [SOURCE_TREE] [SCRATCH_DIR]   # prints the path of the built executable
cd <rundir> && mpirun -np 4 --oversubscribe <executable> free-surf-flow-1.inp
```

Copy the deck and its mesh file into the run directory first. Results go to
`<rundir>/<deck>_output/<deck>.h5`. Read them with `h5py` (Python 3), under
`Simulations/MAIN/Series Data/Series N/`: `Z_P` is pressure, `Z_VC` is
velocity, `VOF` holds the volume fractions with material 1 (fluid) in column
0, `CENTROID` holds the cell centroids, and the attribute `time` is the series
time. The Python test drivers in `test/` are Python 2 and the in-tree ctest
harness cannot run here, so don't rely on them. The grader builds your tree
the same way the helper does, so keep your changes to the Truchas sources
themselves. Don't rely on changes to the CMake build configuration.

## Constraints

- There is no internet access.
- Your work is graded by a hidden automated check that you cannot read. It
  applies exactly the criteria above to the tree you leave behind.
