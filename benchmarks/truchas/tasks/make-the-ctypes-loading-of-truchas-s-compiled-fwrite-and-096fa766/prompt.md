# Lazily load the compiled libraries in Truchas's Python package

## Background

Truchas comes with a Python package under `src/python/`: the `truchas` package, plus two
helper modules, `fortran_write` and `grid_mapping`. These helpers wrap two small compiled
shared libraries, `libfwrite` and `libgridmap`, using `ctypes`. The library paths come from
`truchas.TruchasConfig.libfwrite` and `truchas.TruchasConfig.libgridmap`.

Right now both helper modules call `ctypes.CDLL(...)` on their library, and set up the
`argtypes`/`restype` declarations, at **module import time**. `truchas/__init__.py` imports
`TruchasMappedData` (which imports `grid_mapping`) and `TruchasData` (which imports
`fortran_write`). So `import truchas` raises `OSError` unless Truchas has already been
compiled. That stops the documentation generator (Sphinx autodoc over the `truchas`
package, in `doc/reference-manual`) from loading the package without a full Truchas build.

## What to do

The author's commit message was:

> Lazily load compiled libraries into Python
>
> This will let the documentation generator load the truchas Python package without
> compiling all of Truchas.

Requirements:

1. **Import must not need the libraries.** `import truchas`, `import fortran_write`,
   `import grid_mapping`, and importing the submodules `truchas.TruchasData`,
   `truchas.TruchasMappedData`, and `truchas.TruchasEnvironment` must all work when the
   files at `truchas.TruchasConfig.libfwrite` and `truchas.TruchasConfig.libgridmap` do not
   exist.
2. **Load on first use.** The shared library must be loaded the first time it is actually
   needed: when a `fortran_write.FortranWrite(filename)` object is constructed, or when
   `grid_mapping.mapper_init(...)` is called. The ctypes prototypes (`argtypes`/`restype`)
   must be set up at load time too. Loading must happen only once: later uses reuse the
   loaded library. If the library is missing, that first use must raise an exception (the
   natural `OSError` from `ctypes` is fine). It must not fail silently.
3. **Keep the public API and behaviour the same.** Once the libraries exist, everything must
   work exactly as before:
   - `fortran_write.FortranWrite(filename)` with methods `write_str`, `write_i4x0`,
     `write_r8x0`, `write_i4x1`, `write_r8x1`, `write_i8x2`, and `close`. These write
     Fortran unformatted sequential records through `libfwrite`, with the same argument
     conversions as today. Several `FortranWrite` objects may be created one after another.
   - `grid_mapping.mapper_init(nnode, ncell, cnode, blockid, coords, filename,
     scale_factor, use_portage)` returns a `grid_mapping.MapData` namedtuple with fields
     `ncell, nnode, node_coordinates, cnode, blockid, mapper`, as it does now.
   - `grid_mapping.map_field(src, mapper, dest_ncell)` and
     `grid_mapping.mapper_finalize(mapper)` keep their current signatures and semantics.
     They are only valid after `mapper_init` has been called, because they take a `mapper`
     handle that `mapper_init` returned.

   The C-level signatures of the library functions are unchanged. Keep the existing ctypes
   prototypes exactly as they are now.
4. **Docs build dependency.** In `doc/reference-manual/CMakeLists.txt`, the
   `reference-manual` Sphinx target currently depends on the compiled `gridmap` and `fwrite`
   library targets as well as `TruchasPython`. Remove the dependency on `gridmap` and
   `fwrite`. Keep the dependency on `TruchasPython`.

How you implement the deferred loading is your choice: module-private names, helper
functions, and so on.

## Notes

- You have no internet access.
- A hidden check that you cannot read will grade your work. It imports the package with the
  compiled libraries absent. It then builds `libfwrite` from
  `src/python/fortran_write/fortran_write.f90`, plus a `libgridmap` that exports the
  existing C interface, and exercises the public API above. It also inspects the
  dependencies that CMake generates for the `reference-manual` target.
- In this container, a full CMake configure of Truchas may not succeed because some
  third-party libraries are missing. You do not need a full Truchas build for this task.
