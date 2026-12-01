# Fix segfault when issuing a VOF initialization error

## Background

When Truchas starts up it computes the initial volume fractions from the user's `BODY` namelists. This "VOF initialization" lives in the `compute_body_volumes_proc` module (`src/truchas/setup/vof/compute_body_volumes_proc.F90`). Each MPI rank checks its own cells against the bodies. A rank can fail locally: for example, if none of the bodies contains some point of one of its cells, that rank gets a nonzero `stat` and the error message `Input bodies do not cover the entire domain.`

The local results are then combined across ranks by the module's private routine `error_consolidate(stat, errmsg)`. When any rank has `stat /= 0`, this routine is meant to:

- return a nonzero `stat` on **every** rank, so that the caller aborts the run consistently, and
- give the IO rank an `errmsg` with one line per rank that actually failed, in the existing form `Rank <N> error: <that rank's message>`. `<N>` is the 1-based rank number. Ranks that did not fail get no line.

If no rank failed, the routine leaves `stat` (0) and the computed volumes alone.

## The bug

On a parallel run where the error happens on only some ranks, Truchas crashes with a segmentation fault instead of printing the fatal error message. On the ranks that did not fail, `errmsg` (a deferred-length `character(:), allocatable` argument) was never allocated. `error_consolidate` still uses it as though it holds a value when it builds the buffer that gets gathered to the IO rank.

There is a second, related bug in the same routine. The per-rank status values gathered to the IO rank do not reflect each rank's real status. So even when the run does not crash, the consolidated message also contains `Rank <N> error:` lines (with empty text) for ranks that did not fail.

## What you must do

Fix `error_consolidate` (and anything else in `compute_body_volumes_proc.F90` that needs to change) so that, for any number of ranks and any subset of failing ranks:

1. Nothing crashes, whether `errmsg` is allocated or not on any rank. A rank that did not fail can have an unallocated `errmsg`, and code must not use its value.
2. If at least one rank failed, `compute_body_volumes` returns with `stat /= 0` on **all** ranks. It must return normally: do not abort or stop the program from inside this routine. The caller is responsible for issuing the fatal error.
3. On the IO rank, the returned `errmsg` is allocated. For each failing rank `N` it has a line that names that rank as `Rank N` and contains that rank's original error text, e.g. `Rank 2 error: Input bodies do not cover the entire domain.`
4. No line names a rank that did not fail.
5. If no rank failed, behaviour is unchanged: `stat == 0` everywhere and the computed body volumes are unchanged.

What `errmsg` holds on non-IO ranks after a failure does not matter.

## Constraints

- Keep the fix within `src/truchas/setup/vof/compute_body_volumes_proc.F90`.
- Do not change the public interface of `compute_body_volumes`, or the interfaces of the other `setup/vof` body modules.
- Do not add dependencies on Truchas modules the file does not already use. You may use the facilities of `parallel_communication` and `string_utilities` that are already imported there, such as `collate`, `global_any`, `global_maxval`, `broadcast`, `nPE`, `this_PE`, `IO_PE`, `is_IOP` and `i_to_c`.
- In this container, the full Truchas configure/build may fail at this revision because the prebuilt third-party library stack does not match. The grading check does not use the full application. It compiles the VOF-initialization modules on their own against MPI and PGSLib and runs them on several MPI ranks.
- There is no internet access.
- A hidden check that you cannot read will grade your work. It runs body-volume initialization on 2–4 MPI ranks with different sets of failing ranks, including runs where `errmsg` on the ranks that did not fail is unallocated. It checks points 1–5 above.
