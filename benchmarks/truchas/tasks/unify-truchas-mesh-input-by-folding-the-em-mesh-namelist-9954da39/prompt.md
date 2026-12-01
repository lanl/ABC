# Unify mesh input in Truchas

Truchas currently reads its meshes from two different input namelists: `MESH`
declares the main (general unstructured) mesh used by most physics, and a
separate `EM_MESH` namelist declares the tetrahedral (simplicial) mesh used by
the electromagnetics models. Rework this so that a single, repeatable `MESH`
namelist handles import of both the main mesh and the EM mesh.

Author's summary of the change:

> This modifies the MESH namelist to handle import of both the main mesh and
> the EM mesh. There is a new `mesh_type` variable; the default is
> 'unstructured' which is the type of the main mesh. The EM mesh is now
> identified using the 'simplicial' (equivalently 'electromagnetics') mesh
> type. The change also supports input of arbitrarily many meshes, though
> additional meshes (of either type) must be named. This is currently unused,
> but will support future capabilities of the physics driver.
>
> As part of harmonizing the mesh input, support for obsolete "gap" element
> blocks has been removed, and the `coordinate_scale_factor` variable is
> renamed to `coord_scale_factor`.

## Required behaviour

### The `MESH` namelist

- `MESH` may now appear **any number of times** in an input file. Every
  instance is read, in file order. The relative order of `MESH` namelists in
  the file must not matter (e.g. the EM mesh may be declared before the main
  mesh).
- New variable **`mesh_type`** (character string):
  - `'unstructured'` (default when omitted) – the general unstructured mesh
    used by all non-EM physics (the current main mesh).
  - `'simplicial'` or, equivalently, `'electromagnetics'` – the tetrahedral
    mesh used by the electromagnetics models (what `EM_MESH` used to declare).
  - Any other value is a **fatal input error** (Truchas must terminate
    abnormally, not run).
- New variable **`name`** (character string, optional):
  - A `MESH` namelist without `name` gets an implicit name: `'MAIN'` if its
    type is unstructured, `'EM'` if its type is simplicial/electromagnetics.
    The `'MAIN'` mesh is the one used by the heat/flow/solid-mechanics physics;
    the `'EM'` mesh is the one used by induction/microwave heating.
  - Consequently at most one unnamed unstructured mesh and at most one unnamed
    simplicial mesh may appear. A second unnamed mesh of the same type is a
    **fatal error** (additional meshes must be named).
  - `'MAIN'` and `'EM'` are reserved: explicitly giving `name = 'MAIN'` or
    `name = 'EM'` is a **fatal error**.
  - Two `MESH` namelists with the same explicit `name` is a **fatal error**.
  - Additional named meshes (of either type) are accepted and stored; nothing
    currently uses them, so declaring them must not change results or cause
    errors (they need not be constructed).
- **`coordinate_scale_factor` is renamed `coord_scale_factor`** (real,
  optional, default 1, must be > 0; a non-positive value is a fatal error).
  It applies to meshes of either type. The old spelling
  `coordinate_scale_factor` is no longer a valid `MESH` variable, so a deck
  using it must fail to read (fatal error).
- All other existing variables (`mesh_file`, `rotation_angles`,
  `interface_side_sets`, `exodus_block_modulus`, partitioner/metis options,
  internal-mesh `x_axis`/`y_axis`/`z_axis`/`noise_factor`, …) keep their
  current meaning and must be usable for either mesh type as before (the
  options the old `EM_MESH` accepted must be accepted by a simplicial `MESH`).
- **`gap_element_blocks` is removed.** It is no longer a valid `MESH`
  variable (a deck using it must fail with a fatal error), and the mesh
  machinery that converted gap element blocks into interface links should be
  deleted. Internal interfaces continue to be created via
  `interface_side_sets`.

### `EM_MESH` and mesh construction

- The `EM_MESH` namelist and its reader are retired. The EM mesh is obtained
  exclusively from a `MESH` namelist with simplicial/electromagnetics type.
- Mesh construction must dispatch on the declared mesh type (unstructured vs.
  simplicial); an unknown type must be a fatal error.
- Physics results for existing problems must be unchanged.

### Example (new syntax)

```
&MESH
  mesh_file = 'em-qcyl-hex-void.gen'
  coord_scale_factor = 0.01
/

&MESH
  mesh_type = 'electromagnetics'
  mesh_file = 'em-qcyl-tet.gen'
  coord_scale_factor = 0.01
/

&MESH
  name = 'aux'
  mesh_type = 'simplicial'
  mesh_file = 'em-qcyl-tet.gen'
/
```

### Repository updates

Update the input decks under `test/` (and the enclosure-radiation unit test
input `src/truchas/physics/enclosure_radiation/Test/test_rade.inp`) that use
`EM_MESH`, `coordinate_scale_factor`, or `gap_element_blocks` to the new
syntax. Decks that used gap element blocks (`ds10`, `ds11`, `restart/ds11`)
should instead use the plain meshes already in their directories (`ds10.g`,
`ds11.g`) with `interface_side_sets` covering the full interface (e.g. ds10:
side sets 11 12 13 14, referencing face sets 11/12 and 13/14 in its
interface BCs). The existing regression and unit tests must continue to pass.
Updating the reference-manual documentation is welcome but not graded.

## Grading

Your work will be graded by a hidden check that you cannot read. It builds
the tree, runs existing regression tests (electromagnetics, diffusion with
internal interfaces, restart, flow, solid mechanics, microstructure,
radiation) using input decks written in the new syntax described above, and
runs small decks that exercise every valid and fatal case listed above
(only whether Truchas runs to completion or terminates abnormally is checked,
not the wording of error messages). There is no internet access.

Build/test helpers: `/opt/truchas-tools/configure-truchas.sh Release`,
`/opt/truchas-tools/build-truchas.sh`,
`/opt/truchas-tools/test-truchas.sh -R '<regex>'`.
