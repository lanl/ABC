**Write the task statement for someone who knows the physics but not this
codebase.** That is roughly the position of a competent new contributor, and it is
the right calibration: state the physical or numerical requirement precisely, and
let the solver locate the relevant code themselves unless the commit message named
it.

**Carry the mathematics through.** If the commit message or the change involves a
named method, a formula, a correlation, or a specific discretization, state it in
the task. Truchas changes frequently cannot be re-derived from first principles
within one session — expecting that turns an engineering task into a research
puzzle, which is the failure mode the fairness rule exists to prevent. Naming the
method is not giving away the implementation.

**Be explicit about units and conventions.** Truchas mixes SI quantities,
dimensionless groups, and per-material properties. If your verifier checks a numeric
value, the statement must make the units, sign convention, and reference state
unambiguous. This is a common source of unfair failure: a solver that implements the
right physics with the opposite sign convention has been failed by the statement,
not by its own error.

**Input-deck changes need the keyword contract.** If the task is about a new or
changed input keyword, specify the namelist, the keyword name, its type, its default,
and its valid range — anything the verifier will exercise. A solver cannot guess a
keyword spelling, and making it try is not a test of engineering ability.

**Verifier construction notes for this codebase:**

- Configure once into your own scratch directory, then build only the target you
  need. Use `--target` where a single module or unit-test executable suffices.
- Call the helper scripts by absolute `/opt/truchas-tools/...` path. During
  construction they also happen to be visible elsewhere, but at grading time the
  task's code tree is bind-mounted onto `/workspace` and hides anything the image
  placed beneath it. A verifier relying on that will pass for you and fail in
  production.
- Create scratch directories with `mktemp -d`. Do not assume any build directory
  pre-exists.
- If you assert on floating-point output, choose a quantity whose change is
  comfortably larger than the comparison tolerance, and state the expected value and
  tolerance in the task statement so the solver knows the target.
- Prefer asserting on a computed physical quantity over asserting on log text.
  Truchas diagnostic wording is an arbitrary choice a correct solution could make
  differently.
- Check the polarity result carefully when the pre-change tree *fails to build*
  rather than failing a test. A build failure is a legitimate FAIL, but it can also
  mean your verifier is testing compilability rather than behaviour — which is a much
  weaker benchmark than it appears. Prefer a verifier where both trees compile and
  only the behaviour differs.
