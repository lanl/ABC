# Truchas Task Group — Build & Test Environment

These tasks ask you to implement a change to **Truchas**, a 3D multiphysics
simulation code (incompressible/low-Mach flow, heat transfer, phase change,
species transport, solid mechanics, electromagnetics). Each task's `workspace/`
is a real Truchas source checkout at a fixed point in the project's history;
your job is to make the change described in that task's prompt.

## The toolchain is already present

The container is a self-contained Truchas development environment. **There is
nothing to install and no internet access.**

- Compilers: GNU 11 (`gfortran`, `gcc`, `g++`) with OpenMPI.
- The pinned Truchas third-party library (TPL) stack is baked in read-only at
  `/opt/truchas-tpl`.
- Build tooling: `cmake`, `ctest`, `ccache`, plus the usual build/debug tools.
- Helper scripts (from the dev image) are on `PATH` / under the tools dir:
  - `configure-truchas.sh <build-type>` — configure with GNU 11 and the pinned
    TPLs (`Debug`, `Release`, or `RelWithDebInfo`).
  - `build-truchas.sh` — forwards args to `cmake --build`.
  - `test-truchas.sh` — forwards args to `ctest` (so targeted `-R`/`-E`
    selection works, e.g. `test-truchas.sh -R '<regex>'`).

## Working effectively

- The checkout carries genuine git history up to its cutoff, so `git log`,
  `git blame`, and `git show` work for understanding the surrounding code.
- Configure once, then rebuild incrementally as you iterate; `ccache` makes
  repeated builds fast.
- For verification, prefer building and running the specific ctest(s) relevant
  to your change rather than the full suite.

## Deliverable and how it is graded

Implement the behavior described in the task's `prompt.md`. Your solution is
graded by a hidden verifier that you cannot inspect; it exercises the change
deterministically and reports PASS/FAIL. Match the required behavior precisely,
including any namelist names, defaults, module/type names, and numeric results
called out in the prompt.
