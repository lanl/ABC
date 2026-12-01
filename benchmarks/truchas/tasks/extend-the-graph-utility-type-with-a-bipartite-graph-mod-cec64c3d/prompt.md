# Modify the GRAPH type to support bigraphs

Truchas's general-purpose graph utility (`module graph_type`, derived type
`graph`, in `src/truchas/utilities/graph_type.F90`) currently only describes a
graph on a single set of N nodes. Some callers really need a **bipartite graph
(bigraph)**: directed edges from a *domain* set of N nodes to a separate *range*
set of M nodes. The node-to-cell connectivity builder in the Portage data mapper
(`add_node_to_cell` in `src/truchas/data_mapping/portage_mapper_type.F90`) is one
such caller. It currently builds the node→cell map as a directed graph sized only
by the number of nodes, which is wrong whenever a cell index is larger than the
number of nodes (as it usually is). Fix this by extending the GRAPH type to
support bigraphs, and use that in the mapper.

## Required behaviour

### New initializer: `INIT(N, M)`

- `call g%init(n, m)`, with two **integer** arguments, must initialize `g` as a
  bigraph with `n` domain nodes and `m` range nodes (`n >= 0`, `m >= 0`), with no
  edges. It must be callable through the same type-bound name `init` as the
  existing initializer (i.e. `init` becomes a generic binding).
- The existing `INIT(N [,DIRECTED] [,SELF_EDGE])` must keep working exactly as
  before, including positional calls such as `g%init(n, .true.)`,
  `g%init(n, .true., .true.)` and keyword calls `g%init(n, directed=...)`,
  `g%init(n, self_edge=...)`.
- Re-initializing an object (with either form) must fully reset it, so a graph
  object first used as a bigraph and then re-initialized with `init(n)` behaves
  as an ordinary graph (and vice versa).

### Edges and adjacency in a bigraph

- `ADD_EDGE(FROM, TO)` (scalar `TO` or rank-1 array `TO`) adds directed edges
  from domain node `FROM` (1..N) to range node(s) `TO` (1..M). Range indices
  larger than N must be accepted. No reverse edge is added. Because the two node
  sets are distinct, an edge with `FROM == TO` is an ordinary edge and must be
  stored (it is not a "self edge" and must not be dropped). Duplicate edges are
  stored once.
- The existing bounds assertions on `ADD_EDGE` must check `FROM` against N and
  `TO` against M (for ordinary graphs M = N, so behaviour there is unchanged).
  As for the existing assertions, these are `ASSERT`s: active in builds without
  `NDEBUG`, and an out-of-range index must abort with the usual assertion
  failure.
- `GET_ADJACENCY(XADJ, ADJNCY)` returns the domain-indexed compressed adjacency:
  `XADJ` has size N+1 with `XADJ(1) = 1`, and `ADJNCY(XADJ(j):XADJ(j+1)-1)` is the
  list of range nodes adjacent to domain node j, sorted ascending.

  Example: after `init(3,5)` and edges 1→{5,4,1}, 3→{1,3,5}, the result is
  `XADJ = [1,4,4,7]`, `ADJNCY = [1,4,5,1,3,5]`.

### Methods that do not apply to bigraphs

Only `INIT`, `ADD_EDGE` and `GET_ADJACENCY` are meaningful for a bigraph.
`ADD_CLIQUE`, both forms of `GET_COMPONENTS` (with and without `MASK`), and
`VERTEX_COLORING` must **refuse** to operate on a bigraph: they must terminate
the program with an error (non-zero exit status) rather than return. This check
must be active in all builds, including release builds compiled with `NDEBUG`
— use the always-on `INSIST` macro from `f90_assert.fpp` (the convention in
this code), not `ASSERT`. For ordinary graphs these methods must behave exactly
as they do now.

Do not give `graph_type` any new module dependencies beyond what it already
uses.

### Portage mapper

Change `add_node_to_cell` so that it builds the node→cell connectivity as a
bigraph over (`num_node` domain nodes, `num_cell` range nodes). It must keep its
interface (it takes the `serial_mesh` object and fills `xncell`/`ncell` from the
cell→node data `xcnode`/`cnode`). Result: `ncell(xncell(k):xncell(k+1)-1)` is the
ascending list of cells containing node k, for meshes where `num_cell` exceeds
`num_node`. (This file is only compiled when Portage is enabled, which it is
not in this container, so you cannot rely on the normal build to compile it;
it still has to be correct.)

Update the module's header documentation to describe the new initializer.

## Notes

- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It exercises
  the GRAPH type's public interface (both initializers, edges, adjacency, the
  refusals above, and the existing behaviour for ordinary graphs) in builds with
  and without `NDEBUG`, and exercises `add_node_to_cell` on a small mesh.
- The existing unit test for this module is
  `src/truchas/utilities/Test/test_graph_type.F90` (ctest name `graph_type`).
  You may add tests there. Note that the full CMake configure may not succeed
  against this container's third-party library stack; compiling the module and
  its dependencies (`integer_set_type`, `sort_utilities`, `f08_intrinsics`,
  `kinds`) directly with `gfortran-11 -cpp` is a workable way to test.
