# Fix linear independence matching at many-displacement boundary nodes

## Background

In Truchas solid mechanics, boundary nodes that carry **three or more
displacement boundary conditions** (from `SOLID_MECHANICS_BC` namelists of type
`displacement-n`, `displacement-x`, `displacement-y`, `displacement-z`) are
treated as fully constrained: from the BCs attached to the node, three are
chosen, and the nodal displacement vector `a` is obtained by solving the 3x3
system

    dot(n_i, a) = d_i ,   i = 1, 2, 3

where `n_i` is the (unit) direction associated with the i-th chosen BC (the
face normal for `displacement-n`, or the coordinate axis for
`displacement-x/y/z`) and `d_i` is that BC's prescribed displacement. Any
additional displacement BCs at the node (and any gap-contact BCs) are ignored.

For this to work, the three chosen directions must be **linearly independent**.
Currently the selection only rejects a candidate direction if it is nearly
*parallel* (same sense) to one already chosen. That pairwise test is not a
linear-independence test: it accepts three pairwise-oblique but coplanar
directions (e.g. two rotated face normals in the x-y plane plus the x axis), and
it accepts anti-parallel directions (e.g. an outward face normal `-y` together
with a `displacement-y` BC). In those cases the 3x3 system is singular and the
run aborts (a failed assertion on the LAPACK solve), even though an independent
triple was available among the node's BCs.

## Example that currently fails

A unit cube mesh generated internally (`&MESH` with `x/y/z_axis%coarse_grid =
0.0, 1.0`, a few intervals per axis), rotated about z with
`rotation_angles = 0.0, 0.0, 45.0`. Face set 1 (the original x-min face) has
`displacement-n`, `displacement-x` and `displacement-z` BCs; face set 3 (the
original y-min face) has `displacement-n`. Nodes on the edge shared by the two
faces carry four displacement BCs whose directions are: the two rotated
in-plane face normals, x, and z. The first three are coplanar, so the current
code picks a singular triple and aborts. With BC data consistent with a rigid
translation (e.g. all normal/x displacements 0 and the z displacement 0.03),
the solution should be exactly that uniform translation.

## Required behaviour

- When choosing the three directions at a node with >= 3 displacement BCs,
  walk the node's displacement BCs and accept a candidate only if it is
  **linearly independent of the directions already accepted** (i.e. it is not
  (nearly) in their span — not merely non-parallel to each one individually).
  Parallel and anti-parallel duplicates must both be rejected. Use a modest
  relative tolerance appropriate for unit vectors (the existing code uses
  `1e-2`-scale tolerances); the exact value is your choice.
- Stop once three independent directions are found. Keep the existing
  hard failure if a node with >= 3 displacement BCs does not yield three
  independent directions.
- The prescribed displacement associated with each accepted direction must stay
  paired with that direction.
- Behaviour must be unchanged for nodes whose BC directions are already
  mutually independent (e.g. the standard `displacement-x/y/z` combinations
  used by the existing `stretch-*` and `contact-*` tests).

The hidden check builds Truchas, runs small decks like the example above
(cube meshes rotated about z by various angles, plus an unrotated cube whose
edge nodes carry a `-y` face normal and a `displacement-y` BC together), and
requires each run to complete and produce a displacement field that equals the
rigid translation implied by the BC data (to ~1e-7 absolute). It also runs
existing solid-mechanics regression tests (`stretch-*`, `contact-0`), which
must keep passing.

## Notes

- Build: `/opt/truchas-tools/configure-truchas.sh Release` then
  `/opt/truchas-tools/build-truchas.sh`; tests via
  `/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
- There is no internet access.
- Your work will be graded by a hidden check you cannot read.
