# Update Truchas to Hypre >= 2.29.0

Truchas uses the Hypre linear solver library (via its own Fortran bindings in
`src/truchas/solver/`) for the `hypre_pcg` and `hypre_hybrid` solvers. This
environment's third-party stack (`/opt/truchas-tpl`) provides **Hypre 2.31.0**.
Starting with Hypre 2.29.0 the library must be explicitly initialized before any
Hypre object is created or any Hypre interface is used, and it should be finalized
when the program is done with it. Truchas currently never does this, so with Hypre
2.29–2.31 the Hypre-based solver paths break: e.g. the solver unit-test programs
`test_hypre_pcg_type` and `test_hypre_hybrid_type` (ctest names
`hypre_pcg_type-1p/-4p`, `hypre_hybrid_type-1p/-4p`) abort with an assertion
failure because Hypre returns an error on the first IJMatrix/IJVector operation.

Make the code changes required by Hypre 2.29.0 through 2.31.0 so that Truchas
works correctly with this Hypre.

## Requirements

1. **C bindings.** Make Hypre's `HYPRE_Initialize` and `HYPRE_Finalize` C entry
   points (both `HYPRE_Int f(void)`, declared in `HYPRE_utilities.h`) callable from
   Fortran, alongside Truchas's existing Hypre C bindings.
2. **Fortran API in module `fhypre`.** The `fhypre` module must publicly provide two
   argument-less subroutines:
   - `fHYPRE_Initialize` — initializes the Hypre library;
   - `fHYPRE_Finalize` — finalizes the Hypre library.

   (Fortran is case-insensitive; the names must be exactly these otherwise.) They
   take no arguments and may ignore Hypre's return code. Calling them must be valid
   in a program that has already initialized MPI via
   `init_parallel_communication` (module `parallel_communication`), and Hypre
   IJMatrix/IJVector creation, initialization, setting values, assembly and
   destruction through the existing `fhypre` procedures must then succeed (return
   `ierr == 0`) in serial and in parallel runs. Calling `fHYPRE_Finalize` before
   `halt_parallel_communication` must not cause an error.
3. **Main application.** The Truchas executable must initialize Hypre during
   program startup, right after MPI/parallel communication is initialized, before
   any Hypre object can be created. Put this call in the main driver code
   (`src/truchas/drivers/`) or in the parallel-communication initialization
   (`src/truchas/communication/`).
4. **Unit-test programs.** The standalone Hypre test programs
   `src/truchas/solver/Test/test_hypre_pcg_type.F90` and
   `test_hypre_hybrid_type.F90` must initialize Hypre after
   `init_parallel_communication` so that they run to completion and report their
   existing PASS checks (iteration counts and error tolerances are unchanged) on
   1 and 4 MPI ranks with exit status 0. Do not weaken or alter those tests'
   numerical checks.

## Environment notes

- Configure/build/test with `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh [--target ...]`,
  `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
- The installed Petaca TPL is newer than this tree expects, so some unrelated
  sources in the full `truchas` library fail to compile (e.g. `idaesol_type.F90`,
  `params%name()`); that is **not** part of this task and need not be fixed.
  All of the solver/Hypre/communication modules do compile. (`ninja -k 0` via
  `build-truchas.sh ... -- -k 0` lets you build everything that can be built.)
- There is **no internet access**.
- Your work will be graded by a hidden check that you cannot read. It builds the
  tree against the installed Hypre 2.31, runs the two Hypre unit-test programs on
  1 and 4 ranks, compiles and runs a separate program that uses
  `fHYPRE_Initialize`/`fHYPRE_Finalize` from `fhypre` around IJMatrix/IJVector
  operations, and checks that the main driver initializes Hypre at startup.
