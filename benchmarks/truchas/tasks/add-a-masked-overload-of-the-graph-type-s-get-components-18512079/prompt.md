# Add a method for the connected components of a subgraph (GRAPH type)

Truchas has a `GRAPH` derived type (module `graph_type`) for dynamically building an
N-node graph. Its type-bound `GET_COMPONENTS` method currently returns the connected
components of the whole graph:

```fortran
call g%get_components (ncomp, xcomp, comp)
```

## What to do

Extend the `GET_COMPONENTS` method of the `GRAPH` type with a second version that
accepts a logical mask array defining a subgraph, and returns the connected
components of that subgraph. Both forms must be callable through the same
type-bound name `get_components`:

```fortran
call g%get_components (ncomp, xcomp, comp)          ! existing, must keep working unchanged
call g%get_components (mask, ncomp, xcomp, comp)    ! new
```

Arguments of the new form (positional order as shown):

- `mask` — `logical, intent(in)`, rank-1, of size N (the number of graph nodes).
  `mask(j)` true means node `j` belongs to the subgraph.
- `ncomp` — `integer, intent(out)`: number of connected components of the subgraph.
- `xcomp`, `comp` — `integer, allocatable, intent(out)` rank-1 arrays, allocated by
  the method (callers may pass arrays that are already allocated, of any size).

Semantics:

- The subgraph is the one *induced* by the mask: its nodes are those with
  `mask(j)` true, and its edges are exactly the graph's edges whose both
  endpoints are in the mask. Connectivity must never pass through a masked-out
  node. Masked-out nodes appear nowhere in the output.
- Output uses the same compressed packing as the existing unmasked method:
  `xcomp` has size `ncomp+1`, `xcomp(1) = 1`, and the nodes of component `n` are
  `comp(xcomp(n):xcomp(n+1)-1)`. `comp` has size `count(mask)`.
- Ordering (same convention the unmasked method produces): components are
  numbered in increasing order of their smallest node index, and the nodes
  within each component are listed in ascending order.
- Edge cases: an all-false mask (or a 0-node graph with an empty mask) gives
  `ncomp = 0`, `xcomp = [1]`, and a zero-size `comp`. A node in the mask with no
  in-mask neighbours is its own one-node component. Graphs created with
  `self_edge=.true.` must be handled (self edges do not affect components).
- `size(mask)` must equal the number of nodes (an assertion is appropriate). As
  with the existing method, directed graphs need not be supported.

Example: a 9-node graph with cliques `[1,3,5]` and `[4,6,8,9]`, plus edges 2–5,
2–7 and 4–7. With nodes 2 and 4 masked out, the result is `ncomp = 3`,
`xcomp = [1,4,7,8]`, `comp = [1,3,5,6,8,9,7]`.

Also document the new form in the module's programming-interface header comment,
and add test coverage to the existing graph_type unit test if you like.

## Constraints

- Keep the `graph_type` module self-contained: it may depend only on modules it
  already uses (`integer_set_type`) and the existing `f90_assert.fpp` assertion
  macros. It must compile with gfortran.
- No internet access is available.
- Your work will be graded by a hidden check that you cannot read; it exercises
  both forms of `get_components` on a variety of graphs and masks and compares
  `ncomp`, `xcomp` and `comp` exactly.
