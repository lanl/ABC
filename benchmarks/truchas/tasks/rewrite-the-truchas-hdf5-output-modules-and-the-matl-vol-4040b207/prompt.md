# Migrate Truchas HDF5 output and the `matl` modules off `legacy_mesh_api`

## Background

Truchas is partway through retiring its *legacy mesh* layer. That layer is the
`legacy_mesh_api` module, plus the implementation modules it re-exports from
`src/truchas/legacy_mesh/`: `common_impl`, `mesh_impl`, `vertex_impl`, `cell_impl`,
`ee_gather_impl`, `en_gather_impl`, `nn_gather_impl`, `mesh_face_set_impl` and
`legacy_geometry`. It is a temporary bridge that gives old code a view of the
main mesh, which is really held as an `unstr_mesh` object. You get that object
from `mesh_manager`, e.g. `unstr_mesh_ptr('MAIN')` / `named_mesh_ptr('MAIN')`.
Much of the code already uses the native `unstr_mesh` API. These clients still
go through the legacy layer:

- the HDF5 ("Danu") output modules `truchas_danu_output` and
  `truchas_danu_output_tools`
- the material volume-fraction modules `matl_module` and `matl_utilities`

## What to do

Migrate these four modules to the current mesh structures (`unstr_mesh` /
`mesh_manager` and related current infrastructure), so that they no longer depend
on the legacy mesh layer. The change will be somewhat invasive.

### Requirement 1: no legacy mesh dependency

After your change, none of these four modules may depend on any legacy mesh module
listed above:

- `truchas_danu_output`
- `truchas_danu_output_tools`
- `matl_module`
- `matl_utilities`

This applies **directly** (a `use` of a legacy module) and **indirectly** (going
through some other module that itself uses the legacy layer). It is checked on the
compiled objects, by following symbol references between objects in the `truchas`
library.

Other code may keep using `legacy_mesh_api`. That includes the
`init_legacy_mesh_api` call and `ncells` in `setup_module`. Do not delete the
legacy layer. You may change the interfaces of the four modules, and of their
callers, however you see fit. Example: how `matl_module`/`matl_utilities` learn the
number of on-process cells is up to you. Routines in these modules that nothing
uses any more may be removed.

### Requirement 2: unchanged behaviour and output file contents

This is a pure refactor. The `.h5` output file must keep the same contents, in both
serial and parallel (multi-rank) runs. In particular these datasets must be
semantically identical to what the current code writes:

- `Meshes/DEFAULT/Nodal Coordinates`: one row of (x, y, z) per on-process node,
  written in the internal node order.
- `Meshes/DEFAULT/Element Connectivity`: every cell written as an 8-node
  **degenerate hexahedron**, using the same tet/pyramid/prism-to-hex node
  conventions as today. Entries are **global** (1-based, internal) node numbers.
- `Simulations/MAIN/Non-series Data/CELLMAP` and `NODEMAP`: the maps from internal
  cell and node numbers to the external (Exodus mesh file) numbers.
- `Simulations/MAIN/Non-series Data/BLOCKID`: the cell block (cell set) ID of
  each cell.
- `CELLPART`, `NODEPART`, `NUMPROCS`, and all the per-cycle cell and node fields
  (temperature, density, enthalpy, volume fractions `VOF*`, flow and solid
  mechanics fields, etc.).

Read the existing code to see exactly what is written today. Your migrated code
must produce the same results from the native mesh data.

Restart must keep working. That includes reading material volume fractions from a
restart file, whose data is stored in external cell order.

## Constraints and environment

- **No internet access.** Do not try to download packages.
- The source tree is the Truchas checkout in your workspace. The environment was
  prepared so that this tree builds against the libraries installed in this image.
  That preparation may have made a few small compatibility edits to unrelated files
  (for petaca, hypre, exodus and chaco). Leave them alone; they are not part of this
  task, and the grader applies them itself.
- Build and test with:
  - configure: `/opt/truchas-tools/configure-truchas.sh Release`
  - build: `/opt/truchas-tools/build-truchas.sh`
  - test: `/opt/truchas-tools/test-truchas.sh -R '<regex>'` (all tests: no
    arguments; list tests: `-N`)

  The environment variables `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, etc. are
  preset. If needed, point `TRUCHAS_SOURCE_DIR` at your tree. A full build takes
  well under a minute. The whole regression suite takes about two minutes, and most
  of its tests run on 4 MPI ranks.
- Grading uses a **hidden check that you cannot read**. It builds your tree from
  scratch and confirms the no-legacy-dependency requirement for the four modules. It
  runs a selection of existing regression tests: serial and 4-rank, mixed
  tet/pyramid/prism/hex meshes, multiple cell blocks, multi-material volume
  fractions, and restart. It also checks that the mesh-related datasets in the
  resulting `.h5` files match, exactly, those written by the original code.
  All existing tests must keep passing.
