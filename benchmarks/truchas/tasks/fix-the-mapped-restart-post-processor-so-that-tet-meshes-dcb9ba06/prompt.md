# Fix mapped restarts for tetrahedral meshes (Truchas issue #152)

Truchas comes with a post-processor, `write_restart` (sources under `src/tools/post_processors/`). It reads a Truchas HDF5 output file (`.h5`) and writes a binary restart file. With `-m MESH.exo` it writes a **mapped restart** instead. In that mode the cell fields from the cycle being used are mapped from the simulation mesh stored in the `.h5` file (the source mesh) onto a different ExodusII mesh (the target mesh). The mapping is done with Truchas's grid-mapping (intersection-volume) library.

Internally, Truchas stores every cell as an 8-node hex. A tetrahedron is stored as a degenerate hex with node pattern `[n1,n1,n2,n3,n4,n4,n4,n4]`, where `n1..n4` are the tet's nodes in ExodusII order. Both the `.h5` output and the restart file use this 8-node form.

## The bug

Mapped restarts fail whenever the source mesh or the target mesh is made of tetrahedra. The mesh mapper is handed the degenerate-hex form of the tet mesh and cannot handle it. Depending on the case, the tool either:
- aborts with `FATAL: GET_VOLS_AROUND_ELTA fails ... Abort from routine COMPUTE_INT_VOLUMES` and leaves an empty restart file, or
- crashes with a segmentation fault.

For an all-tet target mesh it also prints the spurious warning `Warning: target mesh contains degenerate hex elements`.

Fix `write_restart -m` so that a tet mesh (all cells tetrahedra) gets to the mesh mapper as a genuine tetrahedral mesh, with 4 nodes per cell, rather than as degenerate hexes. Do this for both the source mesh (read from the `.h5` file) and the target mesh (read from the ExodusII file). Meshes made entirely of hexes must keep working exactly as they do now. Meshes that mix element types, such as wedges or mixed hex/tet, may keep their current behaviour; they do not need to be fixed.

## Required behaviour

The hidden check runs `write_restart` built from your tree on the HDF5 output files and ExodusII meshes already in `test/`:

| role | file |
|---|---|
| hex source / target | `test/vfrad1/vfrad1_golden/vfrad1.h5`, `test/vfrad1/vfrad1.gen` |
| tet source / target | `test/vfrad1-tet/vfrad1-tet_golden/vfrad1-tet.h5`, `test/vfrad1-tet/vfrad1-tet.gen` |
| tet source / target | `test/natural-conv-tet/natural-conv-tet_golden/natural-conv-tet.h5`, `test/natural-conv-tet/square-7-tet.exo` |

(The vfrad1 and vfrad1-tet meshes cover the same geometry.)

For every combination exercised (hex→hex, tet→tet for both tet cases, hex→tet and tet→hex), `write_restart -m <target> -o <file> <source.h5>` must:

1. **Exit with status 0 and write a complete restart file.** The file must not be empty, truncated or crashed.
2. **Keep the restart file format unchanged.** The mesh section must still hold the target mesh in Truchas's 8-node form, so a tet target is still written as degenerate hexes `[n1,n1,n2,n3,n4,n4,n4,n4]`. That connectivity, plus the node coordinates and the header (time, cycle, cell and node counts), must be identical to what a plain, unmapped `write_restart` writes for an `.h5` file on that same mesh.
3. **Map correctly onto an identical mesh.** When the target mesh is the same as the source mesh (hex→hex, tet→tet), the mapped density, temperature, enthalpy and phase volume fractions must equal the unmapped values to within 1e-9 (relative to the field's magnitude, or absolute when the magnitude is below 1).
4. **Map conservatively between different meshes** (hex→tet and tet→hex):
   - Every mapped density, temperature and enthalpy value must lie within the range of the source values.
   - The volume-weighted mean of each of these fields over the target mesh must match the source mean to a relative tolerance of 1e-3.
   - The mapped phase volume fractions must sum to 1 in every cell (within 1e-8).
   - The total volume of each phase must be preserved to a relative tolerance of 2e-3.

   This is the normal behaviour of the existing constant-preserving mapping once the meshes are interpreted correctly.
5. **No spurious warning.** When the target mesh is entirely tetrahedra, `Warning: target mesh contains degenerate hex elements` must not be printed. You do not need to change how the warning behaves for meshes that contain wedges.

Plain (unmapped) `write_restart` must keep working.

## Building and running

The repository's CMake configure does not work against this container's prebuilt third-party library stack for this version of the tree, so do not rely on `/opt/truchas-tools/configure-truchas.sh`. A standalone helper compiles only the sources `write_restart` needs:

```
/opt/truchas-tools/build-write-restart.sh [SOURCE_ROOT] [OUT_DIR]
# SOURCE_ROOT: the Truchas checkout (the directory containing src/); OUT_DIR default /tmp/write-restart-build
# produces OUT_DIR/write_restart
```

The helper compiles these files (plus the vendored Danu library):
- `src/truchas/utilities/{kinds,string_utilities,permutations}.F90`
- `src/truchas/exodus/{exodus_c_binding,exodus_mesh_type,exodus_file_type,exodus_mesh_io}.F90`
- `src/truchas/grid_mapping/*.F90`
- `src/tools/post_processors/{f90_assert,h5out_type,mapped_restart,write_restart}.F90`

The hidden check builds your tree the same way. Keep your changes within these files, and do not add new source files.

When the tool runs, an `EXODUS: Warning: This code was compiled with exodus version 5.14 ...` message appears. It comes from the container's library version mismatch and is harmless.

Example:
```
/opt/truchas-tools/build-write-restart.sh /workspace /tmp/wr
/tmp/wr/write_restart -m test/vfrad1-tet/vfrad1-tet.gen -o /tmp/out.rst test/vfrad1-tet/vfrad1-tet_golden/vfrad1-tet.h5
```

## Constraints

- You have no internet access.
- Your work is graded by a hidden check that you cannot read. It builds `write_restart` from your tree, runs the cases above, and checks the restart files and console output against the requirements listed here.
