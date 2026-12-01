# Truchas: get rid of `parallel_util_module`

## Background

Starting parallel execution in Truchas currently takes two steps. Every program (the main
driver, the Python grid-mapping wrapper, and the unit-test programs) first calls
`parallel_init(argv)` from the legacy `parallel_util_module`. That initializes PGSLib and
fills a `p_info` derived-type variable defined in the legacy `parallel_info_module`. The
program then calls the no-argument `init_parallel_communication()` from the
`parallel_communication` module (`src/truchas/distributed_mesh/parallel_communication.F90`),
which only copies values out of `p_info` into its own public module variables. A few other
places in the code still use the legacy API directly, for example its `Is_IO_PE()` function.

## What to do

The commit message for this change was:

> Eliminate use of parallel_util_module
>
> The functionality of parallel_init was subsumed into init_parallel_communication from the
> parallel_communication module. Both parallel_util_module and parallel_info_module have
> been deleted.

Concretely:

1. **`init_parallel_communication` does the whole job.** Change
   `parallel_communication::init_parallel_communication` so that it takes the command-line
   argument pointer as its argument. Callers declare it as

   ```fortran
   character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:)   ! from pgslib_module; may be null()
   ```

   and pass it positionally: `call init_parallel_communication(argv)`. The routine must
   initialize PGSLib itself, the same way `parallel_init` does now (that is, PGSLib
   initialization with the given `argv`). It must then set the module's public variables
   directly from PGSLib:
   - `nPE`: total number of processes
   - `this_PE`: this process's number, 1-based (`1..nPE`)
   - `IO_PE`: number of the I/O root process (PGSLib's I/O root, which is process 1)
   - `is_IOP`: `.true.` only on the I/O process
   - `delta_IOP`: 1 on the I/O process, 0 everywhere else

   After this single call, the rest of `parallel_communication` (`global_sum`, `collate`,
   and so on) must work, on one rank and on several. No separate `parallel_init` call can
   be needed.

2. **Update every caller** to use the single call: the main driver, the grid-mapping Python
   wrapper, and all the unit-test programs that use the two-step idiom.

3. **Move the remaining legacy-API consumers over.** Code that uses `Is_IO_PE()` or
   anything else from the legacy modules must use `parallel_communication`'s `is_IOP`
   instead, or drop the unused import.

4. **Delete both legacy modules.** `parallel_util_module` and `parallel_info_module` (the
   source files and their `src/truchas/communication` directory) must be removed, along
   with their CMake registration. No Fortran source may still define or `use` either
   module, and no `CMakeLists.txt` may still reference them.

Everything else must behave as before. The whole tree must still configure and build: the
`truchas` library, the `t-*` executable, the Python grid-mapping wrapper, and the unit-test
executables.

## How it is graded

A hidden check that you cannot read grades your work. It:
- confirms that the two legacy modules are no longer defined or used anywhere in the
  Fortran sources (comments are ignored) or referenced from CMake;
- configures and builds the whole tree;
- runs the existing `test_flow_operators-1p` unit test;
- compiles a small program against the built library. The program does
  `use parallel_communication`, calls `init_parallel_communication(argv)` with a null
  `argv` pointer as its only startup step, and runs on 1 and 3 MPI ranks. It checks the
  values of `nPE`, `this_PE`, `IO_PE`, `is_IOP` and `delta_IOP` as listed above, and checks
  that `global_sum` and `collate` work afterward.

## Environment notes

- There is **no internet access**.
- Build helpers: `/opt/truchas-tools/configure-truchas.sh Release`,
  `/opt/truchas-tools/build-truchas.sh` (extra arguments go to `cmake --build`), and
  `/opt/truchas-tools/test-truchas.sh` (extra arguments go to `ctest`). They read
  `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR` and `TRUCHAS_TPL_DIR`.
- The prebuilt third-party libraries in this container do not quite match this source
  snapshot, so a plain configure fails. The hidden check works around this in a scratch
  copy, and you can do the same for local builds. None of the following is part of the
  task, and you do not need to commit any of it (the check applies these shims itself):
  - HDF5: before configuring, seed the build directory's `CMakeCache.txt` with
    `HDF5_hdf5_LIBRARY_RELEASE:FILEPATH=/opt/truchas-tpl/lib/libtruchas-hdf5.so` and
    `HDF5_hdf5_hl_LIBRARY_RELEASE:FILEPATH=/opt/truchas-tpl/lib/libtruchas-hdf5_hl.so`.
  - Chaco is missing. Build a stub `libchaco.so` (for example from
    `int interface(void){return 1;}` using `gcc-11 -shared -fPIC`) and point `CHACO_ROOT`
    at its directory.
  - The installed Petaca library is newer. In a scratch copy, rename
    `parameter_list%name()` to `%path()` and `%set_name(` to `%set_path(`, and pass the
    optional real defaults in `flow/algebraic_turb_model_type.F90` as `default=`.
  - Many regression tests and the hypre unit tests fail in this container whatever you
    change. `test_flow_operators-1p` is known to work.
