**Aim for coverage across subsystems.** Truchas history is dominated by a few
heavily-developed areas (flow, heat transfer). A shortlist of five excellent flow
discretization fixes tests a narrower band of ability than four such fixes plus one
solid-mechanics or electromagnetics task. Between candidates of comparable quality,
prefer the one that broadens the suite — but do not drop a clearly stronger
candidate for the sake of variety.

**Prefer candidates whose verification you can name concretely.** A summary saying
"the existing `vfrad3` regression test covers this" is worth more than one saying "a
test could presumably be written." The former can be constructed directly; the
latter may turn out to be unbuildable, and that discovery happens only after a
construction agent has spent a full session on it.

**Watch for tolerance sensitivity.** A change whose physical effect is small
relative to existing test tolerances is a poor candidate even when it looks elegant,
because the verifier will struggle to distinguish the fixed and unfixed trees. If a
summary does not make clear that the effect is comfortably observable, that is
exactly the kind of single, decision-changing uncertainty the research subagent is
for.

**Prefer commits whose message documented the specification.** Task scope is
calibrated to the commit message, so a commit whose author named the method or
formula converts into a fair, well-posed task. A terse message on a subtle physics
change tends to produce either an unfair puzzle or a task that gives away the
implementation.

**A note on build cost.** A full Truchas build in this container is a few minutes,
not tens of minutes, and `ccache` makes iteration faster still. Do not reject an
otherwise-strong candidate merely because its verification needs a build. Weigh cost
against the measured figures given above.
