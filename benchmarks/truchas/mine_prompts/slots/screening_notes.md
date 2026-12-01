**Read commit messages carefully; they vary widely in quality.** Truchas history
includes both terse one-liners ("fix vfrad bug") and detailed messages naming the
discretization, the formula, or the physical effect involved. A detailed message is
itself a positive signal: it means the specification was written down, so a fair
task can be posed from it.

**Favour, other things equal:**

- Changes to a single physics subsystem with a bounded interface.
- Bug fixes where the message or the diff describes the incorrect behaviour — the
  incorrect behaviour is the reproducer.
- Commits touching `test/` alongside source (see the verification guidance).
- Changes to input-deck handling, where a small deck can drive a precise check.
- Additions of a material model, boundary condition, or source term with a clear
  mathematical definition.

**Be sceptical of:**

- Large mechanical refactors: module reorganizations, mass renames, or whitespace
  and formatting sweeps. Usually no coherent task, and a messy starting state.
- Commits whose real content is a change under `src/packages/` (vendored code).
- Build-system-only changes, unless the change itself is the interesting problem.
- Changes whose only observable effect is on output formatting or diagnostics.
- Commits that are one step of a multi-commit series, where the intermediate state
  is not independently meaningful. The pre-change tree may not even be coherent.
- Version bumps, changelog edits, and documentation-only changes.

**On difficulty calibration for this codebase.** Truchas changes frequently require
real domain knowledge — finite-volume discretization on unstructured meshes, phase
change, radiation enclosures. Some of that is appropriate difficulty for a strong
agent; some is genuinely research-grade and would be unfair regardless of how well
the task were written. Score `difficulty_fit` low for changes that no competent
engineer could reproduce without the original author's physical insight, even where
the diff is small.

**Fortran specifics worth noting.** A change may be subtle in ways the diff
understates: an array-bound or index-base correction, an `intent` change, a
kind/precision fix, or an operation-order change affecting floating-point results.
These can be excellent, precisely-verifiable benchmarks — but check that the effect
is observably larger than test tolerances before scoring verifiability highly.
