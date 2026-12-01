# genre: displace enclosure surfaces by element block, and add `exodus_block_modulus`

Truchas ships a radiation-enclosure preprocessor, **genre** (sources under
`src/tools/RadE/`). It reads an `&ENCLOSURE` namelist, loads an Exodus/Genesis
volume mesh, pulls the enclosure surface out of the mesh using side sets
(optionally masking off element blocks with `ignore_block_ids`), applies
`coord_scale_factor`, optionally translates part of the surface by a constant
vector, and writes an enclosure file. The user-facing namelist is documented in
`src/tools/RadE/manpage.txt`.

Today the part of the surface to be translated is selected by *side set*
(`displace_side_set_ids`). Change genre's inputs as follows.

## 1. `displace_block_ids` replaces `displace_side_set_ids`

Instead of listing side sets whose surfaces are displaced, the user lists the
**element blocks** to be displaced. This is more natural from a user's point of
view.

- New `&ENCLOSURE` variable `displace_block_ids`: integer list (same maximum
  length as the other ID lists), optional. `displace_side_set_ids` is removed.
- If `displace_block_ids` is given, `displacement = dx, dy, dz` is required
  (keep the existing behaviour: it is an error if it is missing or only
  partially specified).
- Every enclosure-surface node that belongs to a surface face whose *source
  mesh element* (the volume element the face was extracted from) lies in one of
  the listed blocks is translated by exactly `(dx, dy, dz)`. All other surface
  nodes are left unchanged. The connectivity/ordering of the extracted surface
  (faces, face-node lists, source-element data) is the same as it would be
  without any displacement — only coordinates change.
- The displacement is applied **after** `coord_scale_factor` (i.e. the
  displacement vector itself is not scaled).
- Error conditions (genre must stop with a fatal error and non-zero exit
  status; message wording is up to you):
  - a listed displaced block ID does not exist in the mesh;
  - a listed displaced block ID is also listed in `ignore_block_ids`;
  - the displaced blocks are connected to the rest of the mesh: any element of
    a block that is neither displaced nor ignored shares a node with an element
    of a displaced block. This check is on the volume mesh blocks and applies
    regardless of the displacement value (even a zero vector) and regardless of
    whether the displaced blocks contribute any faces to the enclosure surface.
  - An ID in `ignore_block_ids` that does not exist in the mesh must also
    remain an error.

## 2. New `exodus_block_modulus`

New optional integer `&ENCLOSURE` variable `exodus_block_modulus`, with the
same purpose as the Truchas `MESH` namelist variable of the same name
(important for mixed-element meshes, where Cubit writes secondary blocks with
offset IDs):

- Immediately after the Exodus mesh is read, and before anything else uses
  block IDs, every element block ID `id` is replaced by `modulo(id, M)` where
  `M` is the modulus. Blocks whose IDs become equal are thereafter treated as
  the same block for every purpose (`ignore_block_ids`, `displace_block_ids`,
  surface extraction). Merges may be reported informationally.
- Default when not specified: `M = 10000` (the Cubit convention for 3-D
  meshes). So, by default, a block with ID 10001 is treated as block 1.
- `M = 0` disables the remapping (IDs are used as written in the file).
- `M < 0` is an input error (fatal, non-zero exit).

## 3. Housekeeping

Update `manpage.txt` and `test/vfrad2/genre_inputs/centered-enclosure.inp`
(which displaced side set 2 — the inner ball's surface — and should now
displace element block 1, the ball) for the new inputs. Optionally, genre may
warn when an ignored block is referenced by one of the surface side sets.

## How your work will be graded

A hidden check you cannot read will grade the result; there is no internet
access. It does **not** use the CMake build (this historical snapshot does not
configure against the libraries in this container). Instead it preprocesses
(`cpp -traditional-cpp -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND
-I src/tools/RadE -P`) and compiles with `gfortran-11` exactly these sources,
linking against `/opt/truchas-tpl/lib` (`-lpetaca -lyajl -lexodus -lnetcdf`,
module files in `/opt/truchas-tpl/lib`):

```
src/truchas/utilities/{kinds,string_utilities,input_utilities}.F90
src/truchas/exodus/{exodus_c_binding,exodus_file_type,exodus_mesh_type,exodus_mesh_io}.F90
src/truchas/distributed_mesh/facet_hash_type.F90
src/truchas/physics/enclosure_radiation/{netcdf_c_binding,netcdf_file_type,rad_encl_file_type}.F90
src/tools/RadE/{scl,f90_assert,re_utilities,re_encl_type,re_exodus_encl}.F90  (+ scl_f77.c)
```

together with a small driver program that does what `genre.F90` does up to
writing the enclosure: `read_enclosure_namelist(lun, params)`, then
`init_encl(e, params, stat, errmsg)` (halting with non-zero exit if
`stat /= 0`), then `e%write(file)`. So keep those public interfaces, and keep
your implementation within these files (do not depend on other modules).

The check runs many `&ENCLOSURE` decks on `test/vfrad3/vfrad3.gen` (blocks 1 =
shell, 2 = core, 3 = casting; core and shell are disconnected from each other
but both touch the casting) and on copies of it with renumbered block IDs, and
compares the written surface coordinates. Every deck it runs specifies both
`ignore_block_ids` and `displace_block_ids`. (Toolchain note: with this
gfortran, an empty array constructor such as `[integer::]` passed as an
optional `default=` argument is treated as *absent* by petaca's
`parameter_list%get`, so code paths relying on that idiom fail with
"no such parameter" when the parameter is unset.)

Only exit status and the written enclosure geometry are checked; log and
error-message wording are not.
