# Truchas: let FLOW_BC specify which material flows in at an inflow boundary (issue #255)

## Background

In Truchas's flow solver (the `FLOW` / `FLOW_BC` namelists, using the volume-tracking
driver for multi-material VOF advection), material can enter the domain through
boundary faces with a `'velocity'` or a `'pressure'` flow boundary condition, wherever
the normal velocity points into the domain. Right now the code cannot be told *what*
material enters. At every inflow boundary face the incoming flux volume is split among
materials in proportion to the volume fractions currently in the adjacent (donor)
boundary cell. So a pipe that starts with water next to the inlet will keep taking in
water forever, and there is no way to inject a different fluid.

## What to implement

Add a way to say which material enters the domain at inflow boundaries:

1. **New `FLOW_BC` namelist variable `inflow_material`.**
   - Type: scalar `integer`.
   - Meaning: the user material number (the `material_number` given in the
     `MATERIAL` namelist) of the fluid that enters the domain through the faces of
     this boundary condition (its `face_set_ids`).
   - Default: unset. When it is absent, behaviour must be exactly what it is now
     (proportional to the donor cell's current material fractions).
   - It applies to boundary conditions with `condition = 'velocity'` or
     `condition = 'pressure'`. For other conditions it has no effect, and setting it
     there must not cause an error.
   - Several `FLOW_BC` namelists may each give their own `inflow_material`.
2. **Volume-tracking behaviour.** On every boundary face covered by a BC with
   `inflow_material = m`, whenever the face flux is *into* the domain, the whole
   inflow flux volume for that face (normal velocity × face area × time step) goes to
   material `m`, and none of it to the other materials. Outflow through those faces,
   and inflow through untagged faces, works as before.
3. This must work with the geometric (interface-reconstructing) volume tracker, which is
   the default whenever more than one material is present. The simple volume tracker
   (`track_interfaces = .false.`) does not need to support the feature. It is enough
   for it to warn that the feature is unsupported there. It must not silently pretend
   the feature works.
4. It must work in parallel (MPI, several ranks) as well as in serial.

You decide how the data flows from the namelist to the volume tracker, and how face
sets are mapped to boundary faces. Existing infrastructure for turning side-set IDs
into boundary-face lists is available in the tree.

## How the result is graded

A **hidden check that you cannot read** grades your work. It builds your tree and runs
short simulations on the 2-D 5×1 pipe mesh `test/free-surf-flow/mesh2.g`. That mesh has
side set 1 at the left end x=−2.5, side set 2 at the right end x=+2.5, and side set 3 on
the remaining sides. Its cells are 0.2 cubes, and each end face has area 0.2. The fluids
are an inviscid "water" (material 1) and "oil" (material 2), both with density 1, plus
void (material 3, density 0) where needed. The setup is the same kind as
`test/free-surf-flow/free-surf-flow-1.inp`. The check asserts on the `VOF` field in the
HDF5 output:

- **Velocity inlet:** the pipe is void except a water slug in −2.5 < x < −2.0. There is
  a `'velocity'` BC of (1,0,0) on side set 1 with `inflow_material = 2`, a `'pressure'`
  outlet (0) on side set 2, and the run goes to t = 4. The check expects:
  - the water volume to stay unchanged;
  - the oil volume to grow to u·A·t = 0.8;
  - the cells behind the slug to be oil, with the water slug moved to about
    1.5 < x < 2.0.
- **Same deck without `inflow_material`:** the existing behaviour must be unchanged.
  Water keeps flowing in, water volume reaches 0.9 at t = 4, and no oil appears.
- **Pressure inlet, on 2 MPI ranks:** the pipe starts full of water. Side set 1 has a
  `'pressure'` BC (0) with `inflow_material = 2`, side set 2 has a `'velocity'` BC of
  (1,0,0) pulling fluid out, and the run goes to t = 2. The check expects 0.4 of oil
  near the left end and 0.6 of water still downstream.

Tolerances are about 1% on these volumes. VOF values in fully filled cells must be
> 0.99.

## Building and running in this environment

There is **no internet access**. Do not try to download or install anything.

The prebuilt third-party libraries in this container are newer than this version of
Truchas expects, so `/opt/truchas-tools/configure-truchas.sh` / `build-truchas.sh` do
not work on the tree directly. A helper handles this:

```
/opt/truchas-tools/truchas-legacy-build [SOURCE_TREE] [SCRATCH_DIR]
```

(If it is missing there, look in `/usr/local/bin` or `/tmp/truchas-legacy-tools`.)
The helper:

- copies the source tree (default `/workspace/truchas`, or `/workspace` if that is the
  tree) to `SCRATCH_DIR/src` (default `/tmp/truchas-legacy`);
- applies build-compatibility shims to that copy only;
- builds the Truchas executable and prints its path.

Re-run it after each edit; rebuilds are incremental and take a few seconds. Run a deck
with `mpirun -np N <exe> deck.inp` from the directory that holds the deck and its mesh.
Output goes to `deck_output/deck.h5`. You can read `VOF`, `CENTROID` and the other
fields under `Simulations/MAIN/Series Data/Series k/` with `python3` + `h5py`. The
Python-2 regression drivers under `test/` do not run here.

Do not depend on edits to build or CMake files; the hidden check applies its own
compatibility shims to a copy of your tree. Put your changes in the Fortran sources.
