# Fix failing diverging-duct-0 with gcc

The parallel regression test `diverging-duct-0` runs on 4 MPI ranks and compares velocity and pressure with an analytic diverging-duct solution. It fails when Truchas is built with gfortran. It does not crash. It produces wrong fields because the parallel **boundary gather** sometimes gives a process the wrong off-process ("ghost") values.

## Background

The module `index_partitioning` (in `src/truchas/distributed_mesh/`) defines the partition descriptor `ip_desc`. It also provides the generic `gather_boundary`, which copies the values of off-process indices from the processes that own them. It has two call forms:

- `call gather_boundary(desc, onP_data, offP_data)`: the on-process values go in, and the values of this process's off-process indices are returned in `offP_data`.
- `call gather_boundary(desc, local_data)`: the same operation in place. The on-process part `local_data(..., :onP_size)` is the input, and the trailing off-process part `local_data(..., onP_size+1:)` is filled in.

Each form exists for `logical`, default `integer`, default `real`, and double-precision `real` data. Each accepts arrays of rank 1, 2 or 3, and the last dimension is always the distributed index. The rank-2 and rank-3 versions work one leading-index slice at a time, so the data slices passed to the internal worker are generally **non-contiguous** array sections.

The communication itself is done by PGSLib (`src/packages/pgslib`), using a communication trace built when off-process indices are added to the descriptor. In some cases the off-process data maps one-to-one, in order, onto PGSLib's supplement buffer. The descriptor then keeps no supplement index, and the gathered data is meant to be used directly as the off-process data. In other cases a supplement index permutes it. With gfortran, the result is wrong when this direct (identity) mapping applies and the destination is a strided section. This is the case that hits rank-2 and rank-3 data in `diverging-duct-0`.

## What you must do

Find and fix the defect so that `gather_boundary` returns exactly the owning process's values for every off-process index. This must hold:

- for all four data types (logical, integer, single, double);
- for array ranks 1, 2 and 3;
- for both the two-argument form and the in-place form;
- both when the off-process data maps directly onto the supplement buffer and when a supplement-index permutation is needed;
- on any number of MPI processes (for example 3 or 4).

Constraints:

- Do **not** modify anything under `src/packages/pgslib/`. The fix belongs in Truchas's distributed-mesh code.
- Keep the public interface of `index_partitioning` unchanged: the names, call forms and argument conventions of `gather_boundary`, and the `ip_desc` type-bound procedures (`init`, `add_offP_index`, `onP_size`, `offP_size`, `local_size`, `global_index`, …).
- Do not add new module dependencies to `index_partitioning.F90`. Today it depends only on `pgslib_module`, `parallel_communication`, `permutations` and the `f90_assert.fpp` macros. It must still compile as part of that small module stack with gfortran-11 at `-O2`.
- Results must be bit-exact. A gather is a copy, not an approximation.

## Environment notes

- There is **no internet access**.
- Your result is graded by a **hidden automated check** that you cannot read. It builds PGSLib and the `index_partitioning` module stack from your tree with gfortran-11/Open MPI. It then runs a multi-rank program that calls every `gather_boundary` specific described above and compares the returned values exactly with the owning process's values.
- Building the full Truchas application with the provided `/opt/truchas-tools` scripts may not work in this container, because of third-party-library version mismatches unrelated to this task. Do not rely on running `diverging-duct-0` itself. PGSLib (`src/packages/pgslib`) can be configured and built on its own with CMake (`-DENABLE_MPI=ON`, using `mpicc`/`mpifort` with `OMPI_CC=gcc-11 OMPI_FC=gfortran-11`). `mpirun` is available if you want to write your own small multi-rank test.
