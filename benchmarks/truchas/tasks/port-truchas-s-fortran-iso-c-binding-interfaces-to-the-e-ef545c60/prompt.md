# Update Truchas's ExodusII bindings to the 8.11 API

Truchas reads and writes Exodus II mesh files through its own Fortran
ISO_C_BINDING interface to the ExodusII C library (the modules under
`src/truchas/exodus/`), and locates that library at configure time with the
CMake find module `cmake/Modules/FindExodus.cmake` (invoked from the top-level
`CMakeLists.txt`).  Both currently target the old ExodusII **5.14** API.

The container provides a modern ExodusII installation (SEACAS exodus, API
version 8.25, header `exodusII.h` and library `libexodus.so` under
`/opt/truchas-tpl`).  Your job is to **update Truchas to the ExodusII 8.11 API**
(the commit being reproduced is titled "update exodus to 8.11 api") so that it
configures against, links with, and correctly reads/writes meshes through this
library.  The installed `exodusII.h` is the authoritative reference for every
constant and C prototype.

## Requirements

1. **CMake detection.** Configuring Truchas must find the installed ExodusII:
   - the library is now named `exodus` (not `exoIIv2c`);
   - the version must be extracted from the header in a form CMake can compare
     (in 8.x, `EX_API_VERS_NODOT` is no longer a literal number; `EX_API_VERS`
     is, e.g. `8.25f`);
   - the top-level `CMakeLists.txt` must require at least ExodusII **8.11**.
   An ExodusII older than 8.11 should not be accepted.

2. **Mode constants.** The public `EX_*` open/create mode parameters exported by
   the `exodus_c_binding` module (`EX_READ`, `EX_WRITE`, `EX_NOCLOBBER`,
   `EX_CLOBBER`, `EX_NORMAL_MODEL`, `EX_LARGE_MODEL`, `EX_NETCDF4`,
   `EX_NOSHARE`, `EX_SHARE`, `EX_NOCLASSIC`) must have exactly the values that
   the installed `exodusII.h` defines (they are bit flags in 8.x, e.g.
   `EX_WRITE = 0x1`, `EX_READ = 0x2`, `EX_CLOBBER = 0x8`, ...).  You may add
   further constants.  The API version that Truchas passes to
   `ex_open_int`/`ex_create_int` should correspond to 8.11.

3. **Argument kinds.** In the 8.x C API many arguments that were `int` are now
   `int64_t` passed by value — notably the entity IDs (`ex_entity_id`) of element
   blocks, node sets and side sets, and the size arguments of `ex_put_init`,
   `ex_put_elem_block`, `ex_put_node_set_param` and `ex_put_side_set_param`.
   Every Fortran interface in `exodus_c_binding` must match the C prototypes in
   the installed header (by-value `int64_t` ↔ `integer(c_int64_t), value`;
   arguments that remain `int`/`int *` stay `c_int`).  Mismatched kinds silently
   corrupt IDs and sizes.

4. **Keep callers working.** The Fortran-side API used by the rest of Truchas
   must keep its current names and signatures: the public procedure names and
   default-integer/`c_int` argument conventions of `exodus_c_binding` that
   `exodus_file_type.F90` and `exodus_mesh_io.F90` use, the `exodus_file` type,
   the `exodus_mesh` type, and `read_exodus_mesh(path, mesh, stat, errmsg)` /
   `write_exodus_mesh(path, mesh, creator, version, stat, errmsg)` in module
   `exodus_mesh_io`.  The data model (`exodus_mesh` components using default
   integers) must not change.

## Behaviour that will be checked

A hidden check (which you cannot read) will configure Truchas against the
installed ExodusII, compile the exodus subsystem (`string_utilities` plus the
modules `exodus_c_binding`, `exodus_file_type`, `exodus_mesh_type`,
`exodus_mesh_io` — and any other source you add to the `truchas` target under
`src/truchas/exodus/`), link a small Fortran test program against those objects
and `libexodus` only, and verify that:

- the `EX_*` constants listed above equal the `exodusII.h` values;
- `read_exodus_mesh` reads multi-block hex meshes with node sets and side sets
  (sizes, block/set IDs, element types, connectivity, set contents and
  coordinates all equal to what the C library reports), **including meshes whose
  element block IDs are negative** (e.g. -11, -12);
- `write_exodus_mesh` produces files whose contents, read back with the C API,
  are identical to the mesh written (again including negative element block IDs),
  both when creating a new file and when **overwriting an existing file**
  (i.e. creation must clobber);
- files written by `write_exodus_mesh` can be read again by `read_exodus_mesh`.

The checked-in meshes in `src/truchas/exodus/Test/*.exo` and the driver
`src/truchas/exodus/Test/test1.F90` are useful for your own testing.

## Environment notes

- No internet access. Do not try to install or download anything.
- Configure/build helpers: `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh [--target ...]` (env vars
  `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_TPL_DIR` control paths).
- The stock TPL prefix has unrelated packaging quirks (HDF5 is installed as
  `libtruchas-hdf5*`, and there is no Chaco library).  A fixed-up overlay prefix
  is prepared at `/tmp/truchas-tpl-overlay`; configure with
  `TRUCHAS_TPL_DIR=/tmp/truchas-tpl-overlay` (re-create it with the same
  symlinks if it is missing).  The hidden check uses an equivalent overlay.
- The full Truchas application does not compile in this container for
  reasons unrelated to this task (petaca API mismatch in other subsystems);
  you do not need to fix that.  Build individual object targets instead, e.g.
  `build-truchas.sh --target src/truchas/CMakeFiles/truchas.dir/exodus/exodus_mesh_io.F90.o`.
- The MPI C wrapper needs `OMPI_CC=gcc-11` (compile C test programs against
  `exodusII.h` with `mpicc`, since that header includes `mpi.h`).
