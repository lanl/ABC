# Fix wrong hydrostatic pressure with temperature-dependent density (Truchas issue #236)

The Truchas source tree is in your working directory (`/workspace`, or `/workspace/truchas` if that is where the checkout lives). It is the 2018 3.1.0-alpha code base.

## The bug

Truchas's **new flow solver** (`src/truchas/flow/`, enabled with `flow = .true.` in `&PHYSICS`; not the legacy "old flow" solver) gives the wrong hydrostatic pressure when a fluid's density depends on temperature.

The temperature dependence is set with the phase property `'density deviation'` in a `&PHASE` namelist. That property is a **relative**, dimensionless deviation δ(T) from the phase's reference density ρ₀ (the `'density'` phase property). The actual density is

    ρ(T) = ρ₀ · (1 + δ(T))

so the absolute density deviation that drives buoyancy is ρ₀·δ(T). The legacy solver already uses this convention. The new flow solver treats δ(T) as if it were already an absolute density deviation. That makes the buoyancy contribution wrong by a factor of ρ₀, which shows up whenever ρ₀ ≠ 1.

Example (this is exactly the existing deck `test/hydrostatic/hydrostatic-10.inp`):

- domain [-5,5]², gravity g = (0, −1, 0)
- one inviscid fluid at rest, ρ₀ = 2, δ(T) = −0.5 (T − 1.5)
- linear temperature T = 1.5 + y/10
- the exact hydrostatic pressure is p = const − 2y + 0.05 y²
- the current code gives p = const − 2y + 0.025 y²

## What to do

1. Fix the new flow solver so that the temperature-dependent density used for the gravity/buoyancy term is the absolute deviation ρ₀·δ(T).
   - In a cell, average material properties by volume fraction as is already done: the cell density deviation is Σₘ vofₘ · ρ₀,ₘ · δₘ(T), normalised the same way the cell density is.
   - Each material's δ is scaled by **that material's own** reference density.
   - Materials with no `'density deviation'` property must behave exactly as before (zero deviation).
2. Re-enable the `hydrostatic-10` regression test (`test/hydrostatic/test10.py`) in `test/CMakeLists.txt`. It is currently registered with the `NOT_WORKING` label. It must stay registered under the name `hydrostatic-10` (4 processors, `FLOW` label) as an ordinary enabled test, without `NOT_WORKING`.

Do not change the meaning of the `'density deviation'` input property or the format of any input deck.

## How the result is judged

A hidden check grades your work. You cannot read it. It will:

- confirm that `hydrostatic-10` is registered in `test/CMakeLists.txt` without the `NOT_WORKING` label;
- build Truchas from your tree;
- run several small hydrostatic problems on 4 MPI ranks for t ∈ [0, 2] with `dt_constant = 0.125`. These use the same mesh (`test/hydrostatic/mesh2.gen`), solver settings, slip boundaries and linear temperature T = 1.5 + y/10 as `hydrostatic-10.inp`, with heat transport on or off. The cases are:
  - single fluids with various ρ₀ and δ(T) = a (T − 1.5);
  - two fluids, one filling each mesh block (y < 0 and y > 0), each with its own ρ₀ and δ;
  - a fluid with no density deviation.

  For every output time (t = 0 and t = 2), the check requires:
  - **Pressure.** Within each single-material region, the cell-centred pressure `Z_P` must match p = const − ρ₀ y − ρ₀ a y²/20 (up to an additive constant) to within 1e-8.
  - **Velocity.** The fluid stays at rest, with max |u| ≤ 1e-10.
  - **Temperature.** When heat transport is on, the temperature stays linear (≤ 1e-10).

## Building and running in this container

This old tree does not configure against the container's newer third-party library stack as-is. You do **not** need to fix that. The grader applies its own build-compatibility adjustments to a private copy of your tree.

To build and test locally, use the helper:

    /opt/truchas-compat/build-copy.sh [SOURCE_TREE] [SCRATCH_DIR]

It copies the tree, applies the same adjustments to the copy, builds it, and prints the executable path on its last line. A rebuild after a small edit takes a few seconds. Run a deck with, for example:

    cd <dir containing deck and mesh> && mpirun -np 4 --oversubscribe <exe> hydrostatic-10.inp

Output goes to `<deck>_output/<deck>.h5`. Python 3 with `h5py` and `numpy` is available for reading it: series under `Simulations/MAIN/Series Data/Series N`, with datasets `CENTROID`, `Z_P`, `Z_VC` and `Z_TEMP`. The repository's own Python test drivers are Python 2 and the ctest harness is not set up for this tree, so drive the binary directly.

You have **no internet access**.
