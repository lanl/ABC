# Element type updates to the `scramble` mesh utility

The Truchas source tree contains a small standalone Exodus/Genesis mesh utility,
`scramble` (under `src/tools/mesh_processors/scramble/`). It reads a mesh, replaces
each element's connectivity with an *equivalent, randomly selected relabeling* of
the element's nodes, and writes the result. Because the scrambled mesh is
geometrically identical to the original, it is used to generate families of
equivalent-but-different meshes for testing order-dependence in the code.

Currently the tool has two shortcomings:

1. It only relabels 8-node hex elements. Blocks of any other type are left untouched.
2. It is not part of the CMake build at all — no `scramble` executable is produced.

## What you must do

### 1. Relabel wedge, pyramid and tet elements too

Extend `scramble` so that, in addition to 8-node hexes (which must keep working),
it relabels **6-node wedges, 5-node pyramids and 4-node tets**.

- Element blocks are identified by their Exodus element-type string. Handle at
  least these spellings: `HEX`, `HEX8`, `WEDGE`, `WEDGE6`, `PYRAMID`, `PYRAMID5`,
  `TETRA`, `TETRA4` (i.e. dispatch on the type family, not only on one exact
  spelling). These blocks have 8, 6, 5 and 4 nodes per element respectively.
  Blocks of other element types may be left unchanged, as today.
- An "equivalent relabeling" is one that is an **orientation-preserving symmetry
  (a proper rotation) of the reference element** – the relabeled element must
  occupy the same space with the same outward orientation, so that it is a valid,
  positively oriented element of the same type in the standard Exodus node
  ordering. Reflections are *not* allowed. The rotation groups have order
  24 (hex), 6 (wedge), 4 (pyramid: rotations about the apex axis, the apex stays
  node 5) and 12 (tet).
- For each element, the relabeling must be chosen at random from the **complete**
  set of rotations of its type (the identity is one of them), with each rotation
  having a non-negligible probability of being selected. A mesh with a few
  hundred elements of a type must, in practice, exhibit every one of that type's
  rotations. The existing random-number seeding behaviour and the `-s SEED`
  command-line option must keep working (any seed, and the default seed, must
  produce a valid result).
- Nothing else about the mesh may change: node coordinates, node sets, element
  block IDs/types/sizes and the element order within blocks stay the same; each
  element must still reference exactly the same set of nodes.

### 2. Keep side sets consistent

Side sets reference element faces by (element, local face number). After an
element is relabeled, its local face numbers change, so every side-set entry for
a relabeled element must have its face number updated so that it refers to the
**same physical face** as before (same nodes, same orientation). The side-set
element lists themselves (and their order) must be unchanged.

Local face numbering follows the ExodusII conventions (face node lists given
counter-clockwise when viewed from outside the element):

| Element | Face 1 | Face 2 | Face 3 | Face 4 | Face 5 | Face 6 |
|---|---|---|---|---|---|---|
| HEX8     | 1,2,6,5 | 2,3,7,6 | 3,4,8,7 | 1,5,8,4 | 1,4,3,2 | 5,6,7,8 |
| WEDGE6   | 1,2,5,4 | 2,3,6,5 | 1,4,6,3 | 1,3,2   | 4,5,6   |         |
| PYRAMID5 | 1,2,5   | 2,3,5   | 3,4,5   | 4,1,5   | 1,4,3,2 |         |
| TETRA4   | 1,2,4   | 2,3,4   | 1,4,3   | 1,3,2   |         |         |

(The tet, wedge and hex tables are the same as those in
`src/truchas/exodus/exodus_mesh_type.F90`.)

### 3. Add the tool to the CMake build

Register `scramble` in the build under `src/tools/mesh_processors/` so that
configuring that directory produces an executable target named **`scramble`**,
built from the sources in `src/tools/mesh_processors/scramble/` and linked
against the `truchas` library target and `${Truchas_LINK_LIBS}`, with an install
rule. The sibling `addgaps` tool in the same directory is already built this way
and is a good model; use only the CMake variables the existing build provides to
those subdirectories (e.g. `Truchas_MODULE_DIR`, `Truchas_LINK_LIBS`,
`NETCDF_INCLUDE_DIR`, `Truchas_BIN_INSTALL_DIR`, `Truchas_LIBRARY_INSTALL_DIR`)
and the existing CMake helper modules (e.g. `FortranPreprocessFiles`).

You may also update the program's `--help` text to describe the newly supported
element types (not checked).

## Notes and constraints

- No internet access is available.
- This 2015-era tree cannot be configured as a whole with the container's
  `/opt/truchas-tools/configure-truchas.sh` (there is no `config/linux-gcc.cmake`).
  Your work is graded by a **hidden check you cannot read**, which configures the
  `src/tools/mesh_processors` CMake directory in a small harness that provides the
  variables and the `truchas` library target that the top-level Truchas build
  normally provides, builds the `scramble` target with gfortran, runs the resulting
  executable (`scramble [-s SEED] INMESH OUTMESH`) on a synthetic Exodus mesh
  containing hex, wedge, pyramid and tet blocks (using the type spellings above)
  with side sets on all faces, and checks the output against the requirements
  above (valid rotations only, every rotation exercised, unchanged geometry/node
  sets, and side-set faces still referring to the same oriented faces).
- To test locally you can compile the tool directly with gfortran-11 (e.g.
  `-cpp -ffree-line-length-none`) together with
  `src/truchas/utilities/string_utilities.F90` and the `src/truchas/exodus/*.F90`
  modules, linking `-L/opt/truchas-tpl/lib -lexodus`. A warning about the Exodus
  library version printed at run time is harmless.
