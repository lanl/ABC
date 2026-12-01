# Add a connected-components method to the `graph` derived type

Truchas has a small utility module, `graph_type` (in `src/truchas/utilities/graph_type.F90`), that defines a `graph` derived type for building an N-node graph dynamically (`init`, `add_edge`, `add_clique`) and then extracting a compact static description (`get_adjacency`, which returns the adjacency structure in the usual compressed `xadj`/`adjncy` format).

Add a method to `graph_type.F90` that finds the **connected components** of the graph.

## Required interface

Add a public type-bound procedure `get_components` to the `graph` type, callable as

```fortran
call g%get_components (ncomp, xcomp, comp)
```

- `ncomp` — `integer, intent(out)`: the number of connected components.
- `xcomp`, `comp` — rank-1 `integer, allocatable, intent(out)` arrays, allocated and filled by the procedure (any previous allocation/contents of the actual arguments must not matter).

## Required semantics

The result uses the same compressed convention as `get_adjacency`:

- `xcomp` has size `ncomp+1`, lower bound 1, with `xcomp(1) = 1` and `xcomp(ncomp+1) = N+1`.
- `comp` has size `N` (lower bound 1) and is a permutation of `1..N`.
- The nodes of component `k` are `comp(xcomp(k):xcomp(k+1)-1)`.
- **Ordering (required, the result must be exactly this):** components are numbered in increasing order of their smallest node (so component 1 always contains node 1, component 2 contains the smallest node not in component 1, and so on), and within each component the nodes are listed in ascending order.
- Two nodes are in the same component iff they are connected by a path of edges added via `add_edge`/`add_clique`. Self edges (graphs created with `self_edge=.true.`) do not affect connectivity beyond the node itself; an isolated node is its own component.
- A graph with `N = 0` gives `ncomp = 0`, `xcomp = [1]`, and a zero-size `comp`.
- Only undirected graphs (the default for `init`) need to be supported; behaviour for directed graphs is unspecified.
- Graphs may have hundreds of nodes; the method should handle long paths (e.g. a chain of ~500 nodes) correctly.

Examples (N = 9, `add_clique([1,3,5])`, `add_clique([4,6,8,9])`):
`ncomp = 4`, `xcomp = [1,4,5,9,10]`, `comp = [1,3,5, 2, 4,6,8,9, 7]`.
After additionally `add_edge(2,[5,7])` and `add_edge(4,7)`: `ncomp = 1`, `xcomp = [1,10]`, `comp = [1,...,9]`.
An edgeless 4-node graph: `ncomp = 4`, `xcomp = [1,2,3,4,5]`, `comp = [1,2,3,4]`.

Also document the new method in the module's header comment alongside the others, and update the unit test program `src/truchas/utilities/Test/test_graph_type.F90` to exercise it (it currently contains a vestigial stub test).

Do not change the existing interfaces of `init`, `add_edge`, `add_clique`, or `get_adjacency`, and keep `graph_type.F90` depending only on `integer_set_type` (and the `f90_assert.fpp` include) as it does now.

## Constraints

- There is no internet access.
- Your solution will be graded by a hidden automated check that you cannot read. It compiles `graph_type.F90` and exercises `get_components` on a variety of graphs, comparing `ncomp`, `xcomp`, and `comp` exactly against the specification above.
