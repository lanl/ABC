# Add optional toolpath partition data

You are working in a Truchas source tree (3-D multiphysics casting/welding code, modern Fortran). Truchas has a **toolpath** subsystem. A `TOOLPATH` object (module `toolpath_type`) describes a 3-D path as a linked sequence of path segments: a semi-infinite start dwell on (-inf, t1], then finite segments [t1,t2], ..., [t(n-1),tn], then a semi-infinite final dwell on [tn, +inf). Each segment's motion is an object of the abstract class `XYZ_MOTION` (module `xyz_motion_class`). It has two concrete types: `DWELL_XYZ_MOTION` (stationary) and `LINEAR_XYZ_MOTION`. The linear motion moves along a straight displacement `dr`. It may accelerate from rest at constant rate A up to speed S, cruise at S, and decelerate at constant rate D back to rest. If the segment is too short to reach S, it accelerates and then immediately decelerates. Without A/D it moves at constant speed S the whole way. Toolpaths are created by `toolpath_factory` (`alloc_toolpath`) from JSON command strings, and from the `TOOLPATH` input namelist (module `toolpath_namelist`).

Your job is to add an **optional partition** of a toolpath. A partition is an ordered list of times, plus the path coordinates at those times, that subdivides each path segment by arclength. The motivating use case is a moving radiation enclosure: view factors are precomputed at a chosen set of configurations along the path, and those configurations are the partition. The new capability must not change how any existing toolpath procedure behaves.

## Required interfaces and behaviour

### 1. `XYZ_MOTION` gets a deferred `partition` binding

Add a deferred type-bound **function** `partition(ds)` to the abstract `xyz_motion` type:

- `ds` is `real(r8), intent(in)`, with ds > 0.
- The result is a rank-1 `real(r8), allocatable` array of times.

Implement it for both concrete types. It must work when called on the concrete types directly, and polymorphically through `class(xyz_motion)`.

- **`dwell_xyz_motion`**: for a finite dwell on [t0, t1], return exactly the two times `[t0, t1]`. For the semi-infinite start or final dwells, return only the single finite end time.
- **`linear_xyz_motion`**: let L = |dr| be the segment length and `n = ceiling(L/ds)`. Return the n+1 times t_0 < t_1 < ... < t_n with these properties:
  - t_0 is the segment start time and t_n is the segment final time.
  - The position at t_j is r0 + (j/n)·dr. In other words, the points are **equally spaced in arclength**, with spacing L/n ≤ ds.
  
  You need to invert the motion's time-to-position profile exactly. That profile is quadratic in t during acceleration, linear during cruise, and quadratic during deceleration. Your inversion must be correct in all of these cases:
  - no acceleration given (constant speed);
  - symmetric or asymmetric acceleration/deceleration with a cruise phase;
  - the case where speed S is never reached (acceleration followed directly by deceleration).

### 2. `TOOLPATH` gets `set_partition` and `get_partition`

These are type-bound procedures of `type(toolpath)`:

- **`call path%set_partition(ds)`** (`ds` is `real(r8)`, > 0) builds and stores the partition inside the toolpath object. The partition is the concatenation of the `partition(ds)` times of every **finite** segment, in order. The two semi-infinite end dwells are not included. A time shared by two adjacent segments appears **only once**.
  - The partition therefore starts at the path start time (the start of the first finite segment) and ends at the path final time (the start of the final dwell).
  - It contains every segment end-point.
  - It is strictly increasing.
  - Within a linear segment of length L there are exactly `ceiling(L/ds)` equal-arclength sub-intervals. A finite dwell segment contributes exactly one sub-interval, from its start time to its end time.
  - Calling `set_partition` again, for example with a different `ds`, replaces the previously stored partition.
  - The partition assumes the overall path is **continuous**: each segment must start at the coordinate where the previous segment ended, compared exactly. If the path is not continuous, `set_partition` must terminate the program with an error and must not return. It has no status argument. This check must stay active in optimized builds compiled with `-DNDEBUG`, where `ASSERT` is compiled out. Use `INSIST` (from `f90_assert.fpp`), `TLS_fatal`, `error stop` or similar.
- **`call path%get_partition(time=..., coord=..., hash=...)`** returns the stored partition. All three arguments are **optional**, `allocatable`, `intent(out)`, and are passed by keyword. Any subset may be requested in a single call.
  - `time(:)` — `real(r8)`, the ordered partition times.
  - `coord(:,:)` — `real(r8)`, shape `(3, size(time))`. `coord(:,j)` is the path position at `time(j)`.
  - `hash(:)` — `character(:), allocatable :: hash(:)`, with character length **7** and one entry per partition point. `hash(j)` is the first 7 characters of the lowercase hexadecimal **SHA-1** digest of the coordinate triple `coord(:,j)`. The digest is computed over the triple's raw native in-memory representation: three `real64` values, 24 bytes. This is exactly what petaca's `sha1_hash_type` produces when you call `update(coord(:,j))` and then `hexdigest()` on a fresh (or just-reset) hash object; that module is available from the prebuilt petaca library.
  - The hashes are meant for naming files tied to each configuration, so there must be no collisions. Different coordinates must never share a hash. If a collision is ever found, abort.
  - If no partition has been set, calling `get_partition` is an error and may abort.

### 3. `TOOLPATH` namelist keyword `PARTITION_DS`

Add the keyword `PARTITION_DS` to the `TOOLPATH` namelist:

- Type: real.
- Optional. There is no default; if it is absent, no partition is generated.
- If it is present:
  - It must be > 0. A value ≤ 0 must be rejected while the namelist is read, with a fatal input error raised through `TLS_fatal`, like the other checks in that namelist reader.
  - It is multiplied by `COORD_SCALE_FACTOR` when that factor is specified, just as path coordinates are scaled.
  - After the toolpath is created, `set_partition` is called with the resulting value, so the toolpath stored in the toolpath table carries the partition.

Example: if `COORD_SCALE_FACTOR = 0.01`, `PARTITION_DS = 30` and the command string is `[["moverel",[100,0,0],1],["dwell",1]]`, the move has length 1.0 and ds = 0.3. That gives 4 sub-intervals of length 0.25, plus one dwell sub-interval: 6 partition points in total.

## Constraints

- No internet access.
- Your work is graded by a hidden automated check that you cannot read. The check builds the modules in `src/truchas/toolpath/` together with basic utility modules (`kinds`, `string_utilities`, `input_utilities`, `truchas_env`, `f90_assert`) and the prebuilt petaca/yajl libraries. It uses stand-ins for `parallel_communication` and `truchas_logging_services`, and exercises the interfaces above directly: motion partitions, toolpath partitions, the namelist, and rejection of a discontinuous path. Keep the toolpath code's dependencies within that set (plus petaca modules such as `sha1_hash_type`), and do not rename existing public procedures or types.
- Numeric checks use tight tolerances (about 1e-9 relative) on times, coordinates and sub-interval arclengths, and exact counts of partition points as defined above.
