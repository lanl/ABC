# Zero out the viscoplastic strain rate when the stress is zero

## Problem

Truchas' solid-mechanics solver supports viscoplastic materials (the
`VISCOPLASTIC_MODEL` namelist, with the `'power law'` and `'MTS'` models). The
plastic strain rate it integrates follows the flow rule

    d(eps_p)_i/dt = (3/2) * G(sigma_vm) * s_i / sigma_vm
    G(sigma_vm)   = sum_m vof_m * f_m(sigma_vm, T)

where `s` is the deviatoric stress (6 components), `sigma_vm` is the von Mises
stress, and `f_m` is the material's viscoplastic strain-rate function.

When the body is stress-free, `sigma_vm` is exactly zero (and so is `s`), and the
evaluation becomes 0/0. Truchas is built with
`-ffpe-trap=zero,invalid,overflow`, so such a run currently aborts with a
floating-point exception (SIGFPE, signal 8) instead of completing.

A simple reproducer: take `test/sm-viscoplastic/viscoplastic-1d.inp` and change
the `traction-n` boundary condition's `traction = 4e6` to `traction = 0`. The run
crashes in the first step.

## Required behaviour

- When the von Mises stress is zero, the plastic strain rate (time derivative of
  the plastic strain) must be exactly zero rather than being evaluated via the
  singular expression. This must hold for any viscoplastic model (power law and
  MTS).
- A viscoplastic simulation of an unstressed body must run to completion and
  terminate normally (exit code 0), serially and on multiple MPI ranks
  (e.g. 1 and 4), under the standard Release build (which keeps the FPE traps).
  Do not disable or weaken the floating-point traps or change build flags.
- In such a run, the output fields `epsdot` (plastic strain rate) and
  `e_plastic` (plastic strain) must be exactly `0.0` (finite, not NaN) in every
  cell at every output time.
- Results for non-zero stress states must be unchanged: the existing
  `viscoplastic-1d` and `viscoplastic-ring` regression tests must still pass.

## Notes

- Build/test: `/opt/truchas-tools/configure-truchas.sh Release`, then
  `/opt/truchas-tools/build-truchas.sh`; run tests with
  `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It builds your
  tree, runs zero-traction viscoplastic decks (power-law and MTS models) and
  inspects the `epsdot`/`e_plastic` output fields, and runs the existing
  viscoplastic regression tests.
