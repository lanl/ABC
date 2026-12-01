# Drop gap elements from the legacy mesh

The Truchas source tree is at `/workspace/truchas` (a 3-D multiphysics code, modern Fortran, CMake + Ninja).

## Background

Truchas still has a *legacy mesh* layer (`src/truchas/legacy_mesh/`) that presents the new distributed mesh (`unstr_mesh`) through the old API (`ncells`, `Mesh%...`, `cblockid`, `ngbr_vrtx`, cell shapes, the cell permutation vectors, and so on). When an Exodus mesh contains **gap elements** (element blocks named by the `MESH` namelist `gap_element_blocks` keyword), the new mesh turns them into *interface links*. The legacy layer then turns those links back into gap elements and appends them to the list of on-process cells. So on every process the legacy `ncells` is `ncell_onP` plus the number of on-process links that came from gap elements. These fake cells then show up in the output: the HDF5 output file has extra cells (with their own block IDs, for example block 10 in `test/ds11`), and there is an output step that overwrites field data on those gap cells with "graphics friendly" values taken from a neighbouring real cell.

## What to do

Change the legacy mesh so it **no longer turns interface links into gap elements and no longer appends them to the on-process cell list**. After the change, the legacy mesh `ncells` value must equal the new mesh's `ncell_onP` on every process (and the global legacy cell count must equal the number of real volume cells in the mesh). This makes it easier to migrate code from the legacy structure to the mesh structure. Every part of the legacy-mesh initialization that sizes, fills or loops over cells (block IDs, vertex connectivity, cell shapes, permutation vectors, etc.) has to stay consistent with the smaller cell count. No component may index past the real cells.

Also **remove the gap-element output fix-up completely**. This is the routine `set_gap_element_output` (module `gap_output`) that copies neighbour-cell values onto gap cells before output. Without gap cells it does nothing. Delete the routine and its module rather than just disabling them, and remove every reference to them (call sites, `use` statements, build-system entries) so the code still builds.

Some legacy API components that nothing uses any more may not be fully valid after this change. That is acceptable as long as everything that is used still works and all tests pass.

## Required observable behaviour

Gap elements in the Exodus mesh must still behave physically as interface links. Only their appearance as cells goes away. In particular:

- **`test/ds11`** (mesh `ds11-gaps.g`, `gap_element_blocks = 10`, run on 4 MPI ranks):
  - The HDF5 output must contain exactly the **1178** real Exodus volume elements: the element connectivity, `CELLMAP`, `BLOCKID`, and the per-cell series fields (`Z_TEMP`, `VOF`, `Z_RHO`, `Z_ENTHALPY`, ...) all have length 1178.
  - `CELLMAP` must be a permutation of 1..1178.
  - `BLOCKID` contains only blocks 1 and 2. The gap block 10 must not appear.
  - The solution on the real cells must not change. At every output cycle (cycles 288 and 505 at t = 2.0 and 2.5), `Z_TEMP` (max relative difference ≤ 1e-5) and the fluid volume fraction `VOF[:,2]` (max absolute difference ≤ 1e-5) must match what the current code produces on those same cells, matched by `CELLMAP`.
- **`test/ds10`** (mesh `ds10-gaps.g`, `gap_element_blocks = 21 24` plus `interface_side_sets = 12 13`, 4 ranks):
  - The output must contain exactly **128** cells, all with `BLOCKID` 1.
  - The final temperature must match the test's exact piecewise-linear solution to a relative error ≤ 1e-7 on **every** written cell. No cells need to be excluded any more.
- All other existing tests (`/opt/truchas-tools/test-truchas.sh`) must still pass. That includes every test whose input uses `gap_element_blocks` or `interface_side_sets`, the restart tests, and the unit tests.

The `test/ds11/ds11_golden/ds11.h5` reference file in the tree was made with the old behaviour (it includes the 48 gap cells), so the in-tree `ds11` ctest will fail against it once your change is in. That is expected. The hidden check compares against reference data regenerated for the new behaviour, as described above. You may regenerate that golden file if you want to, but you don't have to.

## Building and testing

```
/opt/truchas-tools/configure-truchas.sh Release   # always configure first
/opt/truchas-tools/build-truchas.sh               # parallel build (~seconds)
/opt/truchas-tools/test-truchas.sh -R '<regex>'   # e.g. -R '^ds1[01]$'; -N to list
```

The environment has already put a Chaco library into the TPL prefix. It has also made a few small source-compatibility edits so this snapshot builds against the newer Petaca/HYPRE libraries in the image (`%name()` → `%path()`, `set_name` → `set_path`, `default=` keywords in `algebraic_turb_model_type.F90`, and `HYPRE_Initialize` in `hypre_ext.c`). Leave those edits in place. They are unrelated to this task.

## Constraints

- No internet access is available.
- Your work will be graded by a hidden check that you cannot read. It builds your tree, runs ds11 and ds10 on 4 ranks, checks the requirements above, checks that the gap-element output routine/module is gone, and runs the rest of the test suite.
