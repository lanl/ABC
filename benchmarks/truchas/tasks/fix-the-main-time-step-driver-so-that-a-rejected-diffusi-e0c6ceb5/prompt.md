# Truchas: fix material advection when a diffusion-solver step is retried (issue #523)

## Background

In the Truchas main time-stepping loop, a cycle with fluid flow and volume
tracking enabled together with heat transfer (the diffusion solver) proceeds as:

1. the volume tracker advects the fluid materials over the step `dt`, using the
   current face fluxing velocities, and updates the material volume fractions;
2. the diffusion solver (heat transfer / phase change) attempts the step;
3. if the diffusion solver rejects the step, the driver reduces `dt` to the size
   suggested by the diffusion solver and retries the step (the log shows
   `Diffusion solver step failed; retrying with reduced step size`);
4. once a step is accepted, the flow solver runs, and so on.

## The bug

When the diffusion solver rejects a step and the step is retried, the retried
advection does not start from the material distribution at the beginning of the
step. The volume fractions already advected during the rejected attempt are left
in place in the global material state, so the retry advects them again. Every
rejected attempt therefore moves material one extra time, so a run with retries
produces wrong volume fractions and does not conserve material volume. For
example, in a 1-D inflow problem the fluid interface ends up downstream of where
it should be, and the inflowing material's total volume is greater than what
actually entered through the inlet.

## Required behaviour

Fix this so that, when flow and volume tracking are enabled and a
diffusion-solver step is rejected, the material volume fractions are put back to
their values at the start of the step (the values from before that step's
advection) before the step is retried. Each retry must advect, once, from that
start-of-step state with the reduced `dt`. After the fix, a run where the
diffusion solver rejects and retries steps must give the same material
distribution as one where every step was accepted the first time, apart from
the different step sizes.

Concretely, this is the behaviour that will be checked: a 1-D uniform inviscid
plug flow (speed `v`, free-slip walls, pressure outlet) through a channel that
starts filled with one fluid. A second fluid comes in through the inlet
(`inflow_material`), heat transfer is on, and the diffusion-solver tolerances
are tight enough that the run gets several "retrying with reduced step size"
events. At the final time `t` the following must hold:

- the inflowing fluid's total volume must equal exactly what entered through the
  inlet, `v * t * A` (to within 1e-6 cell volumes);
- its volume-fraction profile must be the exact sharp plug: cells full up to the
  interface at `x = v*t`, one partially filled cell, and empty cells beyond
  (to within 1e-6);
- volume fractions in each cell must sum to 1, and temperatures must stay
  within the range of the initial and inflow temperatures.

Runs where no step is rejected must not change, and configurations without flow
or without volume tracking must keep working as before. Single-rank runs must be
correct, and the fix must also be correct in parallel: only on-process cells
own volume-fraction data in the material state.

## Notes

- Do not change input-deck syntax, defaults, or output formats.
- The prebuilt third-party libraries in this container (`/opt/truchas-tpl`)
  are newer than this source snapshot expects. Examples: the petaca
  `parameter_list` API has `path()`/`set_path()` where this code calls
  `name()`/`set_name()`, a Chaco library may have to be supplied, and newer
  hypre wants `HYPRE_Initialize()` called before objects are created. The hidden
  grader makes its own compatibility adjustments for these issues before
  building your tree. You may make similar local tweaks to build and test, but
  that is not part of the task and you do not need to keep them.
- Build/test helpers: `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh` (passes arguments through to
  `cmake --build`), `/opt/truchas-tools/test-truchas.sh` (passes arguments
  through to `ctest`).
- There is no internet access.
- Your solution will be graded by a hidden check that you cannot read. It
  builds your tree and runs simulations like the one described above.
