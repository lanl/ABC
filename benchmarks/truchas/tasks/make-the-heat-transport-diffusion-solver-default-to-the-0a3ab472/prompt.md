# Set default HT preconditioner to BoomerAMG

Truchas is LANL's 3-D multiphysics code for casting and welding (modern Fortran,
CMake build). The source tree is in your working directory.

## Problem

The heat-transport / species diffusion solver is configured by the
`DIFFUSION_SOLVER` input namelist. Its `NLK_PRECONDITIONER` keyword (a string,
not case-sensitive) chooses the preconditioner for the nonlinear Krylov (NLK)
solver:

- `'SSOR'` selects SSOR (tuned by `PC_SSOR_SWEEPS`, etc.)
- `'HYPRE_AMG'` selects HYPRE BoomerAMG (tuned by `PC_AMG_CYCLES`, etc.)
- any other value is a fatal input error: `unknown value for NLK_PRECONDITIONER: ...`

If `NLK_PRECONDITIONER` is **left out** of the deck, the default is supposed to
be HYPRE BoomerAMG. It does not work. Any heat-transport deck that omits the
keyword aborts during heat-transport preconditioner initialization (an error
like `FATAL: HTSD_PRECON_INIT: processing $.precon: ...`), because the
preconditioner never gets told which method to use.

## Required behaviour

1. When `NLK_PRECONDITIONER` is omitted, the diffusion solver must use HYPRE
   BoomerAMG with exactly the same settings and defaults it would get from an
   explicit `nlk_preconditioner = 'hypre_amg'`. That includes the AMG-specific
   keywords: `PC_AMG_CYCLES` and the other AMG options are still honoured when
   given, and get their usual defaults when they are not. The results must be
   the same as the explicit `'hypre_amg'` run.
2. `'SSOR'` and `'HYPRE_AMG'` (in any letter case) must work as they do now.
3. An unrecognized `NLK_PRECONDITIONER` value must still stop the run with a
   fatal error that names `NLK_PRECONDITIONER`.

As a concrete check: take the existing regression deck `test/ds11/ds11.inp`
(it sets `nlk_preconditioner = 'hypre_amg'` and `pc_amg_cycles = 2`) and delete
the `nlk_preconditioner` line, or delete both that line and the
`pc_amg_cycles` line. Run either variant on 4 MPI ranks. It must finish
normally and match the stored golden output `test/ds11/ds11_golden/ds11.h5`
to the tolerances the existing `ds11` test uses: identical cycle numbers, and
max relative temperature error and max absolute fluid volume-fraction error of
at most 1e-6. The existing `ds1` (SSOR) and `ds11` regression tests must still
pass.

You may fix this anywhere along the path from the namelist to the
preconditioner that it ends up building. Do not change the input-deck
interface or the existing tests or golden data.

## Environment notes

- There is no internet access.
- A hidden check that you cannot read will grade your work. It builds your
  tree and runs heat-transport decks like the ones described above.
- Build and test tooling: `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh`, `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
  This tree is older than the TPL stack in `/opt/truchas-tpl`. Before your
  session starts, a compatibility overlay of that stack is prepared at
  `/opt/truchas-compat-tpl` (or `/tmp/truchas-compat-tpl` if `/opt` is not
  writable). Set `TRUCHAS_TPL_DIR` to it before you configure. You are not
  expected to change the build system.
