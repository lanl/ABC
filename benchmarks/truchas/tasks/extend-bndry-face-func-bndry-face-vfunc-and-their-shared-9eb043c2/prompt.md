# Allow flow boundary conditions on non-boundary (internal) mesh faces

You are working in a checkout of **Truchas**, LANL's Fortran multiphysics code
for casting and welding. This is preparation for a feature where flow
boundary conditions can be put on *internal* mesh faces, i.e. faces that have
a cell on both sides (for example an interface side set inside the domain).
At the moment the mesh-function machinery rejects such faces outright.

## Background

`bndry_face_func` and `bndry_face_vfunc` (in `src/truchas/mesh_functions/`)
are the scalar- and vector-valued face functions that boundary conditions are
built from. They are set up step by step: `INIT(MESH)`, then one or more calls
to `ADD(F, SETIDS, STAT, ERRMSG)`, then `ADD_COMPLETE()`. Both types group the
faces using the shared `bndry_face_group_builder` type, whose
`ADD_FACE_GROUP(SETIDS, STAT, ERRMSG)` currently returns:

- `STAT = 1` if any of the faces is already in an earlier group,
- `STAT = 2` if any of the faces is not a mesh boundary face,
- `STAT = 0` otherwise. A nonzero `STAT` also comes with a message in `ERRMSG`.

An unknown face set ID also produces a nonzero `STAT`, as it does now.

## Required changes

1. **Optional `bndry_only` argument on the init methods.** Add an optional
   dummy argument `bndry_only` (`logical, intent(in), optional`) as the second
   argument after `mesh` to all three of these:
   - `bndry_face_func%init(mesh [, bndry_only])`
   - `bndry_face_vfunc%init(mesh [, bndry_only])`
   - `bndry_face_group_builder%init(mesh [, bndry_only])`

   It must also work as a keyword argument, e.g.
   `call f%init(mesh, bndry_only=.false.)`.

   - If `bndry_only` is absent or `.true.`, behaviour stays exactly as it is
     now: faces that are not boundary faces are rejected (`STAT = 2` from the
     group builder, and a nonzero `STAT` from `bndry_face_func%add` /
     `bndry_face_vfunc%add`).
   - If `bndry_only` is `.false.`, the boundary-face check is skipped. Face
     sets made up partly or entirely of internal faces are accepted
     (`STAT = 0`). Those faces become part of the object's `index` list, and
     `compute(t)` evaluates the function on them just as it does on boundary
     faces.
   - Everything else is unchanged in both modes. Overlap with an earlier group
     still gives `STAT = 1`, unknown face set IDs still give a nonzero `STAT`,
     and the groups returned by `get_face_groups` and the `index`/`value`
     arrays have the same meaning as before.
   - Each `init` call sets the mode for that object by itself. Re-initialising
     an object without `bndry_only` brings back the default boundary-only
     behaviour, even if the object was previously initialised with
     `bndry_only=.false.`.

   Update the documentation comments at the top of these modules to describe
   the new option.

2. **The flow BC factory must allow internal faces.** The flow
   boundary-condition factory builds the scalar and vector face functions for
   flow BCs (velocity Dirichlet / no-slip, pressure Dirichlet, and so on) from
   the BC parameter list (sublists with `condition`, `face sets`, `data`). Its
   scalar and vector allocation procedures must create those face functions in
   the mode that allows non-boundary faces. A flow BC whose `face sets` name
   internal faces must then be accepted and must contain those faces, instead
   of aborting with `error generating boundary condition: <n> faces not on
   boundary`. BCs on ordinary boundary faces must give the same results as
   before.

3. **Momentum prediction must skip internal velocity-Dirichlet faces.** When
   the flow prediction step accumulates the momentum-advection right-hand side
   (`accumulate_rhs_momentum`), it adds an inflow contribution for each
   velocity-Dirichlet face, using the BC velocity. Right now that loop assumes
   every such face is a boundary face (second adjacent cell index
   `fcell(2,f) == 0`). That is only checked by an `ASSERT`, which is compiled
   out in Release builds. Change the loop so that any velocity-Dirichlet face
   with two adjacent cells (`fcell(2,f) /= 0`) is skipped: an internal face
   adds **no** Dirichlet-velocity momentum flux. The regular
   interior-face donor-cell upwind treatment already accounts for the flux
   across that face. The treatment of real boundary velocity-Dirichlet faces
   (an inflow flux `flux_volumes` < 0 contributes
   `-value * dot(flux_volumes, density) / volume`) must not change, and
   neither must the rest of the routine.

Keep all existing public interfaces and type components working. Existing
callers that pass only `mesh` must compile and behave as before.

## Constraints

- You have **no internet access**.
- A **hidden check that you cannot read** will grade your work. It compiles
  the relevant Truchas modules from your tree and runs small Fortran programs
  that check the behaviour above, both directly through the three `init`
  methods and the `add` / `add_face_group` / `compute` procedures, and through
  the flow BC factory and the momentum-prediction right-hand-side assembly.
  Your code must compile with gfortran.
- Note: at this revision the full CMake build of Truchas may not configure in
  this container, because some build prerequisites are missing. If you want to
  check that your changes compile, you can compile the changed modules
  directly with `gfortran-11 -cpp -ffree-line-length-none`. The third-party
  modules and libraries are in `/opt/truchas-tpl/lib`.
