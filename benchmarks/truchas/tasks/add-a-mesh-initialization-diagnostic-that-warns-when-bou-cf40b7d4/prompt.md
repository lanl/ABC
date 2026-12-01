# Add a diagnostic for incomplete side-set coverage of the mesh boundary

Truchas (in this repository) reads an Exodus II mesh, and users put boundary conditions on the mesh boundary by naming side sets (face sets) from the mesh file. If some faces on the external boundary are in **no** side set, the user cannot fully specify boundary conditions there, and nothing currently tells them about it. (Upstream issue #115: "Add diagnostic for incomplete side set specification of boundary".)

Add a check to mesh initialization that finds such faces and writes a warning to the log.

## Required behaviour

When an unstructured (non-EM) mesh such as the main `MESH` mesh is initialized, run this check once, after the distributed mesh has been built and before initialization of that mesh is reported as finished. In the log, the warning must come after the line `Initializing mesh "MAIN" ...` and before `Mesh "MAIN" initialized`.

**Which faces count ("unassigned boundary faces"):** a face is counted if all of the following hold:

1. It is a boundary face of the global mesh.
2. It belongs to no face set (side set) at all.
3. It is not a face of an interface link. Link faces are the matched pairs of faces made by `gap_element_blocks` or `interface_side_sets` in the `MESH` namelist. They are internal interfaces, not real external boundary, so they must never be reported.

**If there are no unassigned boundary faces:** write nothing. No warning, and no new `Warning:` line in the mesh-initialization part of the log.

**If there are N > 0 unassigned boundary faces:** write one warning message using the standard Truchas warning logging facility, so its first line starts with `Warning: `. The message must contain:

- **The count.** On the first line of the warning, the first integer that appears must be N, the total number of unassigned boundary faces in the whole mesh. Example: `Warning: 49 boundary faces do not belong to any face set or interface.`
- **A note** that it may then be impossible to specify a complete set of boundary conditions. The wording is up to you.
- **A sample of centroids.** Report the face centroids of exactly `min(N, 10)` distinct unassigned boundary faces, one face per line.
  - Each centroid line must contain exactly three numbers, the x, y, z coordinates of the centroid, in mesh coordinates.
  - The centroid is the arithmetic mean of the face's node coordinates.
  - Print at least 5 significant digits, e.g. `(  1.25000E+00,  7.50000E-01,  2.00000E-01 )`. Parentheses, commas and spacing are up to you.
  - Between the warning's first line and `Mesh "MAIN" initialized`, no other line (in the warning or anything else you write there) may contain exactly three numbers.
  - Which faces you sample, and in what order, is up to you, as long as the faces are distinct and all unassigned.

You may also write decorative lines around the message (for example rows of `*`). Make sure the warning above is the first `Warning:` line written during that mesh's initialization.

**Parallel correctness:** Truchas is MPI-parallel and the mesh is partitioned across processes, with ghost (off-process) faces duplicated on neighbouring processes. Requirements:

- The reported count must be the global total, counting each face exactly once.
- The sampled centroids must also be distinct global faces.
- The output (count, number of centroid lines, validity of each centroid) must be correct for any number of MPI ranks, e.g. 1, 3 and 4.
- The message must be written once, through the logging services (which write only from the I/O process).

## Notes

- The relevant data (face set membership masks, link face indices, face-node connectivity, node coordinates, on-process face counts, and the parallel collate/broadcast/distribute utilities) already exists in the distributed-mesh code. Finding it is part of the task.
- The hidden check builds Truchas with GNU Fortran 11 (`gfortran-11`) and Open MPI. Keep your change to Fortran source in the existing code base. Do not depend on build-system changes.
- The `/opt/truchas-tools/configure-truchas.sh` helper expects a `config/linux-gcc.cmake` that this older revision does not have, so it may not configure this tree as-is. You do not need a working full build to finish the task, but your code must compile with gfortran 11.
- You have **no internet access**.
- Your work will be graded by a **hidden automated check that you cannot read**. It builds the code, makes several small hexahedral Exodus meshes, and runs Truchas on 1 and several MPI ranks. The meshes cover:
  - full side-set coverage, including faces in more than one side set;
  - more than 10 unassigned faces;
  - fewer than 10 unassigned faces next to a gap-element interface;
  - full coverage plus a gap-element interface.

  For each run the check verifies that the warning is absent or present as required, the reported count, the number of centroid lines, and that every reported centroid is the centroid of a distinct unassigned boundary face.
