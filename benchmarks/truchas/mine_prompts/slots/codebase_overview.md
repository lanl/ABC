Truchas is a 3-D multiphysics simulation code for metal casting and welding
processes, developed at Los Alamos National Laboratory. It solves coupled
incompressible flow with free surfaces, heat transfer with phase change,
solidification, electromagnetics (induction heating), and solid mechanics on
unstructured meshes.

**Language and layout.** Predominantly modern Fortran (2003/2008 features:
derived types, type-bound procedures, modules), with some C and C++ for interfaces
to third-party libraries. The build is CMake + Ninja.

- `src/truchas/` — the bulk of the physics and infrastructure, organized by
  subsystem: `flow/`, `heat_species_transport/`, `solid_mechanics/`,
  `electromagnetics/`, `materials/`, `mesh/`, `distributed_mesh/`, `output/`,
  `input/`, `setup/`, `toolpath/`, `functions/`, `physics/`.
- `src/packages/` — vendored or closely-coupled third-party sources.
- `test/` — the regression suite: per-problem directories, each with an input deck
  and a Python driver comparing output against reference values.
- `config/` — CMake toolchain fragments (`linux-gcc.cmake` and similar).

**Testing.** Tests are registered with ctest. Most are *regression* tests: they run
a small simulation from an input deck and compare fields against stored reference
data within tolerances, driven by Python scripts under `test/`. There are also
unit-test executables for lower-level modules (mesh operations, function
evaluation, material models), which tend to be faster and more targeted.

**What a change usually looks like.** Commits typically touch one subsystem: a
correction to a discretization or boundary condition, a new material or boundary
model, an input-deck keyword, an I/O format change, or a build fix. Many physics
changes are accompanied by a new or updated test directory, which is a strong
signal for verifiability.

**Parallelism.** Truchas is MPI-parallel and most tests run on a small number of
ranks. Serial correctness is generally a prerequisite for parallel correctness, so
a change's effect is usually observable in a small-rank run.
