# Add basic scalar boundary-condition support code to Truchas

Truchas is in `/workspace` (the Truchas source tree; modern Fortran, CMake build).
Add a small, reusable layer for describing **time-dependent scalar data on boundary faces**
of an unstructured mesh (`UNSTR_MESH`). It is meant to be used later by physics kernels for
Dirichlet or flux boundary conditions, but **nothing in Truchas has to use it yet**. This
change is purely additive: three new Fortran modules, compiled into the `truchas` library.

The original commit was titled "Add basic scalar BC support code (not yet used)".

## Build integration

The three modules must be compiled into the `truchas` library target, so that any program
linked against `truchas` (and using the Truchas module directory, as the existing unit tests
under `src/truchas/*/Test` do) can `use` them. Follow the existing convention: each source
directory under `src/truchas/` has a `TruchasFiles.cmake` that is `include`d from
`src/truchas/CMakeLists.txt`. Putting the new code in a new directory (for example
`src/truchas/mesh_functions/`) with its own `TruchasFiles.cmake` is the natural choice. The
code must compile with gfortran 11. Existing code you will need includes `base_mesh_class` /
`unstr_mesh_type` (face sets, `get_face_set_bitmask`, `face_set_mask`, face nodes
`xfnode`/`fnode`, node coordinates `x`), `bitfield_type`, `parallel_communication`,
`scalar_func_class`, `scalar_func_containers` and `const_scalar_func_type`.

## Required public interface

The module, type, procedure and component names, argument order, and the argument
characteristics below are all required. A hidden test program calls them directly, passing
arguments by position.

### 1. Module `bndry_func_class`: abstract type `bndry_func`

```fortran
type, abstract, public :: bndry_func
  integer,  allocatable :: index(:)   ! public component
  real(r8), allocatable :: value(:)   ! public component, real64
contains
  procedure(...), deferred :: compute  ! subroutine compute(this, t)
end type
```

* `compute(this, t)`: `class(bndry_func), intent(inout) :: this` and `real(r8), intent(in) :: t`
  (`r8` is `real64`). It fills `value` with the data for time `t`.
* `index(j)` is a mesh (face) index and `value(j)` is the datum for that index. Client code
  works with polymorphic `class(bndry_func)` variables, so `index`, `value` and `compute` have
  to be reachable through the base type.

### 2. Module `bndry_face_group_builder_type`: type `bndry_face_group_builder`

This helper object builds a grouped list of boundary faces, specified one group at a time by
face-set IDs. Type-bound procedures:

* `init(mesh)`: initializes the object (any previous state is discarded). `mesh` is the mesh,
  an `UNSTR_MESH`. Accepting `class(base_mesh)` is fine. The dummy needs the `target`
  attribute because the object keeps a reference to the mesh and does not copy it.
* `add_face_group(setids, stat, errmsg)`:
  * `integer, intent(in) :: setids(:)`
  * `integer, intent(out) :: stat`
  * `character(:), allocatable, intent(out) :: errmsg`

  This defines the next group: every (local) mesh face that belongs to **any** face set whose
  ID is in `setids`, i.e. the union of those sets. Results:
  * `stat = 0` on success. The group is recorded, and groups are numbered 1, 2, ... in the
    order of the successful calls.
  * `stat = 1` if any of the specified faces already belongs to a previously defined group.
  * `stat = 2` if any of the specified faces is not a boundary face. Boundary faces are the
    faces with bit 0 of `mesh%face_set_mask` set.
  * Some nonzero `stat` (any value is accepted) if `setids` contains an unknown face-set ID.
  * If both the overlap and non-boundary conditions hold, check overlap first (`stat = 1`).
  * When `stat` is nonzero, `errmsg` gets a message (the wording is up to you). The failed
    call has **no effect**: no group is created and no faces are claimed, and later calls
    behave as if the failed call never happened.
  * In a parallel (MPI) run, `stat` must be **collective**: every process returns the same
    value, even if the offending faces exist on only some processes. Use the global
    reductions in `parallel_communication`, such as `global_count`.
* `get_face_groups(ngroup, xgroup, index)`:
  * `integer, intent(out) :: ngroup`
  * `integer, allocatable, intent(out) :: xgroup(:), index(:)`

  `ngroup` is the number of groups. `xgroup` has size `ngroup+1`, with `xgroup(1) = 1`. The
  face indices of group `n` are `index(xgroup(n):xgroup(n+1)-1)`, so
  `size(index) = xgroup(ngroup+1) - 1`. Each face appears at most once. Within a group, faces
  may be in any order. On each process the groups list that process's local faces: every
  on-process face (index `<= mesh%nface_onP`) of the group must be listed. Including the
  off-process (ghost) faces of the group is allowed.

### 3. Module `bndry_face_func_type`: type `bndry_face_func`, which extends `bndry_func`

This type holds the data for a scalar boundary condition and knows how to evaluate it. It is
defined incrementally:

* `init(mesh)`: `type(unstr_mesh), intent(in), target :: mesh`. Starts the definition and
  keeps a read-only reference to `mesh`.
* `add(f, setids, stat, errmsg)`:
  * `class(scalar_func), allocatable, intent(inout) :: f`
  * `integer, intent(in) :: setids(:)`
  * `integer, intent(out) :: stat`
  * `character(:), allocatable, intent(out) :: errmsg`

  The function `f` is used for the boundary faces in the face sets `setids`. Grouping and
  error semantics are exactly those of `add_face_group` above: `stat` 0, 1, 2, or nonzero
  for an unknown ID, collective, and a failed call has no effect. On success, the allocation
  of `f` is **moved** into the object, and `f` is returned **unallocated**. On failure the
  function is not associated with any faces. `add` may be called any number of times, or
  not at all.
* `add_complete()`: final setup after all `add` calls. Afterwards `index` is allocated and
  holds the faces of all groups. `value` is allocated with the same size as `index`. If
  `add` was never called (or never succeeded), both are allocated with size 0, and `compute`
  is still valid.
* `compute(t)`: for each `j`, set `value(j) = f%eval([t, x, y, z])`. Here `f` is the function
  of the group that face `index(j)` belongs to, and `(x, y, z)` is the face centroid, computed
  as the average of the face's vertex coordinates. The argument vector passed to `eval` has
  length 4 (time first, then the three coordinates). `compute` may be called repeatedly with
  any sequence of times, increasing, decreasing or repeated, and every call must leave
  `value` correct for the `t` given. You may optimize, for example by skipping
  re-evaluation when `t` equals the time of the last call, or by evaluating a
  `const_scalar_func` only once. Optimizations are allowed but not required.

## What the hidden check does

A hidden check (you cannot read it) builds the `truchas` library from your tree and links a
unit-test program against it. The program reads a small hexahedral Exodus mesh with several
side sets: some on the boundary, some made of interior faces, and some overlapping each
other. It runs on 1 and on 4 MPI ranks. Among other things it checks:

* the `stat` values from `add_face_group` and `add` (0, 1, 2, nonzero for an unknown ID), and
  that every rank agrees on them;
* that failed calls leave the object unchanged;
* `ngroup`, the `xgroup`/`index` layout, and group membership, including groups made from
  several overlapping face sets;
* that `f` is unallocated after a successful `add`;
* that `value` matches the analytic function of `[t, x, y, z]` at the face centroids within a
  relative tolerance of about 1e-10, over several `compute` calls with different and repeated
  times. Both a `const_scalar_func` and a space- and time-dependent user `scalar_func` are
  used.

Face ordering within `index`, error-message wording and internal data layout are not checked.

## Notes

* There is no internet access.
* This is an older (2018) snapshot. The stock helper `/opt/truchas-tools/configure-truchas.sh`
  may not configure it out of the box against the installed modern third-party libraries.
  The hidden check applies its own toolchain-compatibility adjustments; do not rely on any
  particular unrelated build fix being present. Keep your change focused on the new
  modules and their build wiring.
