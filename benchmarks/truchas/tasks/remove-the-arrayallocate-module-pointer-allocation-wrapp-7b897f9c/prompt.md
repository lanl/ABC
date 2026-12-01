# Delete `ArrayAllocate_Module.F90` from Truchas

You are working in a checkout of **Truchas**, LANL's Fortran multiphysics code for casting and welding simulation. The code tree is in the current workspace. Sources are under `src/truchas/` and vendored packages are under `src/packages/`.

## Background

`src/truchas/utilities/ArrayAllocate_Module.F90` defines the module `ArrayAllocate_Module`. It provides the generic procedures `ArrayCreate` and `ArrayDestroy`. These are thin wrappers that allocate and deallocate *array pointers* of rank 1–3, for real, integer and logical data, given explicit lower and upper bounds and a message string. There is little reason to use them instead of the intrinsic `ALLOCATE` and `DEALLOCATE` statements. Only a few callers still use them. Retire the module.

## What to do

1. **Convert every remaining user of the wrapper** to the intrinsic `ALLOCATE` / `DEALLOCATE` statements. This means every `use ArrayAllocate_Module` and every call to `ArrayCreate` / `ARRAYCREATE` or `ArrayDestroy` / `ARRAYDESTROY`, anywhere in the Fortran sources, including `.fpp` include templates. Find the callers yourself.
   - Keep the same array shapes **and bounds** the wrapper calls produced. For example, a call with bounds `0, nfc, 1, ncells` must still give an array indexed `(0:nfc, 1:ncells)`.
   - Where it is safe, you may (and are encouraged to) turn a variable that was a `POINTER` only so the wrapper could allocate it into an `ALLOCATABLE`. Automatic deallocation then lets you drop explicit `DEALLOCATE`s.
   - Do **not** change anything to `ALLOCATABLE` that is the target of a pointer association, or that must stay a pointer for another reason. Examples:
     - an array that a preconditioner pointer is pointed at with `=>`
     - the shared storage behind the ragged "var_vector" arrays (`Var_Vector_Module`), whose individual vectors point into sections of one big array
     - derived-type components declared `POINTER` elsewhere that other code tests with `ASSOCIATED`

     The result must compile.
2. **Delete the module and its stale hand-rolled test harness**:
   - `src/truchas/utilities/ArrayAllocate_Module.F90`
   - `src/truchas/utilities/Test/ArrayAllocate_Test.f90`
   - `src/truchas/utilities/Test/Makefile.ArrayAllocate`
   - `src/truchas/utilities/Test/Output_Module.f90`. This is only a helper for that test program; nothing else uses it.
3. **Remove the module from the build lists.** No `CMakeLists.txt` or `*.cmake` file may still reference `ArrayAllocate`.

After your change, no Fortran source under `src/` may contain, in code (comments don't count), a reference to `ArrayAllocate_Module` or any identifier beginning with `ArrayCreate` or `ArrayDestroy`. Case doesn't matter.

## Behaviour must not change

This is a pure refactor. All affected code must behave exactly as before. In particular:

- **Var_Vector_Module** (`CREATE`, `DESTROY`, `SIZES`, `FLATTEN`/`VECTOR`, for the integer, real and logical var_vector types):
  - `CREATE(array, sizes)` still allocates one contiguous block of `sum(sizes)` elements. It stores a pointer to that block in `array(1)%Container` and points each `array(i)%V` at its consecutive section, with `array(i)%L = sizes(i)`. Zero-length entries are allowed, and an empty `array` is a no-op.
  - `FLATTEN` still returns a pointer aliasing that block.
  - `DESTROY` still frees the block (no memory leak), nullifies `Container` and every `V`, and sets every `L` to `-1`.
- **Turbulence**: with `turbulence_model = 'alg'`, `turbulence_allocate` still allocates `Nu_Turb` with `ncells` elements and sets them to zero.
- **Everything else**: the discrete-operator gradient routines, the non-orthogonal pressure projection and its orthogonal preconditioner matrix, and the boundary-condition setup must compute exactly what they did before.

## Building

All Fortran sources under `src/truchas/` must still compile with the container's GNU Fortran compiler, `gfortran-11`. Tests and tools directories are excluded. Code is preprocessed with `cpp` as the project normally does. Don't introduce compiler-specific extensions or new dependencies.

Note: this is a 2016-era tree. Its own CMake build may not configure with the toolchain in this container. If it doesn't, check your edits by preprocessing and compiling the affected sources (and their module dependencies) directly with `cpp` and `gfortran-11`.

## Constraints

- No internet access is available.
- Your work will be graded by a hidden automated check that you cannot see. It checks the structural requirements above, compiles the Fortran sources, and exercises the preserved behaviours described above at run time.
