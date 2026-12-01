**Strongest signal: the commit adds or modifies a test.** Truchas convention is
that a behavioural change comes with a test directory under `test/` or an addition
to a unit-test program. When a commit touches `test/`, a natural targeted check
usually already exists — it is the strongest available evidence that the change is
verifiable.

**Good verification shapes here**, roughly best first:

1. A unit-test executable covering the changed module. Fast, deterministic, and
   narrowly scoped.
2. A specific regression test whose comparison fails without the change. Slower,
   but exercises real physics end to end.
3. A short input deck driven through the built binary, asserting on a specific
   computed quantity or a specific error message.
4. Compilation of a single target. A weak check on its own — it proves the code
   builds, not that it is correct — and acceptable only for changes that are
   genuinely about interfaces or build configuration.

**Be wary of tolerance-only comparisons.** Many Truchas regression tests compare
floating-point fields within tolerances. That is fine when the change produces a
difference comfortably larger than the tolerance, and useless when it does not:
a verifier that passes on the unfixed tree is worthless. If a change's effect is
within noise of the existing tolerance, treat it as poorly verifiable.

**Avoid depending on:**

- Wall-clock timings or performance measurements — not deterministic.
- Exact formatting of log or diagnostic output, unless the change is specifically
  about that output. Log wording is an arbitrary choice a correct solution could
  make differently.
- Output file byte-for-byte equality. HDF5 and similar containers embed
  timestamps and library versions.
- Rank-count-dependent behaviour, unless the change is specifically about
  parallel decomposition.
- Absolute paths inside the build tree, which differ between construction and
  grading.

**Prefer physics-visible assertions over structural ones.** Checking that a
computed temperature, a phase fraction, or a conservation residual takes the right
value is much harder to satisfy accidentally than checking that a symbol exists or
that a file was written.
