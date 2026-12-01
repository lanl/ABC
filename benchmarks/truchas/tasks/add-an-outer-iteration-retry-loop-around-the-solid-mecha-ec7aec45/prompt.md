# Truchas: outer (restart) iterations for the nonlinear solid-mechanics contact solve

## Background

Truchas' solid-mechanics solver computes the displacement field each step by
calling an NLK nonlinear solver (accelerated inexact Newton / fixed point
iteration with NKA acceleration and a preconditioner). Without gap contact the
problem is linear. With gap contact (`SOLID_MECHANICS_BC` of type
`gap-contact`) the problem is nonlinear, and convergence depends strongly on a
good preconditioner. Currently, if a single NLK solve does not converge within
`maximum_iterations`, the solid-mechanics step fails immediately (e.g. the run
aborts with a fatal "NLK-SM did not converge" error during the initial-state
computation or a step).

## What to implement

Add "outer iterations" for nonlinear contact behaviour: when contact is
present, drive the NLK solver multiple times, restarting it so that it begins
afresh (NKA history restarted and the preconditioner update re-applied, as
happens at the start of every NLK solve) as the iterate gets closer to the
solution.

1. **New input keyword.** Add an integer variable `maximum_outer_iterations`
   to the `SOLID_MECHANICS` namelist (read on the I/O rank and available on all
   MPI ranks, like the other variables of that namelist).
   - Meaning: the maximum total number of NLK solve attempts per
     solid-mechanics solve (initial-state computation and every time step)
     when contact is present. A value of `N` means at most `N` calls of the
     nonlinear solver in total (so `1` means no retry at all, `2` means one
     retry, etc.).
   - Default: **5** (when contact is present and the keyword is not given).
   - Valid values: `[0, ∞)`; it is only exercised with values ≥ 1.
   - When contact is **not** present, the problem is linear and the outer
     iteration count is always **1**, regardless of any value given for
     `maximum_outer_iterations` (the keyword is still accepted without error).

2. **Retry behaviour.** In a solid-mechanics solve, call the NLK solver; if it
   converges, stop and accept the result. If it fails and attempts remain,
   call the solver again, starting from the displacement iterate where the
   previous attempt ended (the previous-time-level state passed to the solver
   is unchanged). Only if all attempts fail is the solve reported as failed
   (with the existing failure path/error). Each attempt is limited by
   `maximum_iterations` iterations as before. An informational log message
   on each retry is welcome but its wording is up to you.

3. **New default for `maximum_iterations`.** The default value of the
   `SOLID_MECHANICS` keyword `maximum_iterations` (maximum NLK iterations per
   solve attempt) becomes **500** (previously 100) for solid mechanics, with
   and without contact. Explicitly specified values are still honored.

4. Update the reference manual page for the `SOLID_MECHANICS` namelist
   (`doc/reference-manual/SOLID_MECHANICS_Namelist/index.rst`) to document the
   new keyword and the new `maximum_iterations` default. Existing test input
   decks that only set `maximum_iterations = 500` may have that line removed
   since it is now the default (optional).

Existing behaviour and results must otherwise be unchanged: the existing
solid-mechanics regression tests (e.g. those under `test/sm-stretch`,
`test/sm-contact`, `test/contact-box-open`, `test/contact-box-close`) must
still pass.

## How it will be checked

The result is graded by a hidden check you cannot read. It builds Truchas
(Release) from your tree and runs small input decks on 1–4 MPI ranks, for
example a variant of `test/contact-box-open` with small `maximum_iterations`
values (which needs retries to converge) and a contact-free stretch problem
that needs more than 100 but fewer than 500 NLK iterations. It checks which
runs complete and which abort due to non-convergence, according to the
semantics above, checks that completed runs give the physically correct
stresses/displacements, and runs the existing contact regression tests.

Build/test commands available: `/opt/truchas-tools/configure-truchas.sh Release`,
`/opt/truchas-tools/build-truchas.sh`, `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.

There is no internet access.
