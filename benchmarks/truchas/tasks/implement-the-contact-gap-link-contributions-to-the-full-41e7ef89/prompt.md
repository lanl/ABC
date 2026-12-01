# Implement contact contributions to the BoomerAMG solid-mechanics preconditioner

## Background

Truchas' solid-mechanics solver (`src/truchas/solid_mechanics/`) solves the
quasi-static displacement equations with an NLK nonlinear Krylov iteration. Two
preconditioners are available, selected with the `&SOLID_MECHANICS` namelist
variable `preconditioner_method`:

- `"ds"` – a diagonal-scaling (Jacobi) preconditioner, and
- `"boomeramg"` (the default) – a full sparse-matrix preconditioner, assembled
  as a parallel CSR matrix and handed to hypre BoomerAMG.

Displacement boundary conditions and gap-contact conditions are implemented as
penalty terms in the residual by a family of node-based BC classes (one per
combination of contact surfaces and displacement constraints at a node, e.g. one
contact + zero displacements, one contact + one displacement, two contacts, …).
Each class supplies its residual contribution and its contributions to the
diagonal and full-matrix preconditioners.

For the full-matrix (BoomerAMG) preconditioner the **contact part of these BCs
is currently missing**: the contact BC classes leave their full-matrix hook as a
no-op or `TODO` (only the displacement-constraint part is handled), and the
preconditioner's CSR matrix graph contains only the cell-based finite-element
connectivity. As a result, contact problems fail to converge with BoomerAMG
(e.g. `NLK BCE solve FAILED ... / SM initialization failure: NLK-SM did not
converge`), and every contact test deck currently works around this with
`preconditioner_method = "ds"`.

## What to do

Implement the contact contributions to the BoomerAMG preconditioner so contact
simulations converge with the full-matrix preconditioner.

The gap-contact residual at a node `n1` linked to a node `n2` across a gap
surface with unit normal `n` is (per contact surface)

    r(:,n1) += n * λ(s, t_n) * ( n·f(n2) + p·σ(n1)·s ),   s = n·u(n2) − n·u(n1),

where `f` is the total (internal) nodal force, `p` the contact penalty, `σ` the
per-node stress scaling factor, `t_n = −n·f(n1)/area` the normal traction, and
`λ` the smooth contact factor (`contact_factor` in `sm_bc_utilities`). The
contact+displacement combination types use the analogous expression with their
own projection direction(s) and weighting, exactly as already written in their
residual (`apply`) routines. The preconditioner should approximate the Jacobian
of this residual with respect to displacement:

1. **Penalty/displacement coupling** – the derivative of the `p·s` term, which
   couples node `n1` both to itself and to its linked node `n2`.
2. **Linked-stress (chain) term** – `f(n2)` depends on the displacements of all
   nodes in the finite-element stencil of `n2`, so its derivative is the
   `n2` rows of the internal-force (stiffness) operator, projected onto the
   contact direction and placed in the rows of `n1`.
3. **Matrix graph** – the CSR graph used for the BoomerAMG matrix must be
   extended so that the entries required by (1) and (2) (node `n1` ↔ linked
   node `n2`, and node `n1` ↔ every DOF in the force stencil of `n2`) exist
   before assembly, including on multiple MPI ranks.

The derivative of the contact factor `λ` itself may be neglected (it is only
active when surfaces are barely touching). The existing `"ds"` preconditioner
and all non-contact behaviour must keep working. Contact BC types for which a
contact term is not needed to converge the cases below may keep their existing
behaviour, but every contact type exercised by the decks below must work.

Finally, remove the `preconditioner_method = "ds"` workaround from the contact
test decks so they use the default BoomerAMG path.

## Acceptance criteria (hidden check)

Your work will be graded by a hidden automated check that you cannot read. It
configures and builds your tree with the standard Release build and runs the
existing ctest regression tests (4 MPI ranks, as registered). It does **not**
use your versions of the input decks listed below; it overwrites them with
canonical versions identical to the current decks except that the
`&SOLID_MECHANICS` block is exactly as follows (all other namelists unchanged):

| Test (ctest name) | Deck | `&SOLID_MECHANICS` contents |
|---|---|---|
| `contact-0` | `test/sm-contact/contact-0.inp` | `preconditioner_method = "boomeramg"`, `abs_stress_tol = 1e-11`, `abs_displ_tol = 1e100`, `rel_displ_tol = 1e100` |
| `contact-1` | `test/sm-contact/contact-1.inp` | `preconditioner_method = "boomeramg"`, `abs_displ_tol = 1e100`, `rel_displ_tol = 1e100`, `nlk_max_vectors = 5`, `maximum_iterations = 500` |
| `contact-box-open` | `test/contact-box-open/contact-box-open.inp` | `preconditioner_method = "boomeramg"`, `abs_stress_tol = 1e-15`, `abs_displ_tol = 1e100`, `rel_displ_tol = 1e100`, `nlk_max_vectors = 10`, `maximum_iterations = 500` |
| `contact-box-close` | `test/contact-box-close/contact-box-close.inp` | `preconditioner_method = "boomeramg"`, `abs_stress_tol = 1e-15`, `abs_displ_tol = 1e100`, `rel_displ_tol = 1e100`, `nlk_max_vectors = 15`, `maximum_iterations = 500` |
| `stretch-contact` | `test/sm-stretch/stretch-contact.inp` | `preconditioner_method = "boomeramg"`, `abs_displ_tol = 1e100`, `rel_displ_tol = 1e100` (defaults otherwise) |

The canonical `stretch-contact.inp` additionally constrains all three
displacement components on both end face sets: face set 1 has
`displacement-x`, `displacement-y`, `displacement-z` all `= 0`; face set 2 has
`displacement-x = 1`, `displacement-y = 0`, `displacement-z = 0` (plus the
existing `gap-contact` BC on face set 10). The `test/sm-stretch/compress-contact.inp`
and `compress-x.inp` decks are also replaced, but only because they share a
directory; their `&SOLID_MECHANICS` blocks drop `preconditioner_method`
(`compress-contact`: `maximum_iterations = 500`, `nlk_max_vectors = 5`, displ
tolerances 1e100; `compress-x`: `maximum_iterations = 2000`, displ tolerances
1e100, `abs_stress_tol = 1e-10`).

Required to pass:

- `contact-0`, `contact-1`, `contact-box-open`, `contact-box-close`,
  `stretch-contact` — each must converge and match its existing reference
  values within the tolerances in its existing Python driver.
- The non-contact solid-mechanics tests `stretch-x`, `stretch-y`, `stretch-z`,
  `stretch-rotated`, `stretch-tet`, `stretch-wed`, `shear`, `sm-restart`,
  `viscoplastic-1d` must continue to pass.

Do not modify the Python test drivers, meshes, or golden reference data in
those test directories; the check verifies they are unchanged. (`contact-2`,
`viscoplastic-ring`, `stretch-hex`, `stretch-mixed`, and `thermoelastic` are not
graded.)

## Building and testing

```
/opt/truchas-tools/configure-truchas.sh Release
/opt/truchas-tools/build-truchas.sh
/opt/truchas-tools/test-truchas.sh -R '^(contact-0|contact-1|contact-box-open|contact-box-close|stretch-contact)$'
```

(`TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R <name> -VV` shows full
output for one test.) A full build takes seconds; the tests above take a few
seconds.

## Constraints

- There is no internet access; do not attempt to download packages or clone
  repositories.
- The result is graded by a hidden check you cannot read, as described above.
