# Add pyramid element support to the `exodus_mesh_type` module

Truchas's `exodus_mesh_type` module (`src/truchas/exodus/exodus_mesh_type.F90`)
holds ExodusII mesh data in memory and provides three type-bound procedures on
`exodus_mesh` that depend on the element topology of each element block:

- `side_size_list(elem_type)` – number of nodes on each side of an element type;
- `side_node_list(elem, side [, reverse])` – the nodes on one side of an element;
- `side_set_node_list(n)` – the concatenated node list of side set `n`
  (analogous to ExodusII `ex_get_side_set_node_list`).

Currently these understand only tetrahedral, wedge and hexahedral blocks
(`'TETRA'/'TETRA4'`, `'WEDGE'/'WEDGE6'`, `'HEX'/'HEX8'`). Element blocks of the
ExodusII 5-node pyramid type are not recognized: `side_size_list` returns a
null pointer, and `side_node_list`/`side_set_node_list` return null pointers for
anything involving a pyramid element. Add pyramid element support (this closes
issue #203).

## Required behaviour

Pyramid blocks must be recognized when the block's `elem_type` is `'PYRAMID5'`
or `'PYRAMID'` (both spellings occur in real Exodus files). The existing
spellings for tet, wedge and hex blocks must keep working exactly as before.

Use the ExodusII node and side numbering convention for the 5-node pyramid
(nodes 1–4 form the quadrilateral base, node 5 is the apex). The five sides,
listed by local node numbers in counter-clockwise order with respect to the
**outward** normal (the same convention used by the existing tet/wedge/hex
data), are:

| Side | Local nodes | Size |
|------|-------------|------|
| 1 | 1, 2, 5 | 3 |
| 2 | 2, 3, 5 | 3 |
| 3 | 3, 4, 5 | 3 |
| 4 | 1, 5, 4 | 3 |
| 5 | 1, 4, 3, 2 | 4 |

Concretely:

1. `side_size_list('PYRAMID5')` and `side_size_list('PYRAMID')` return a
   pointer to the array `[3, 3, 3, 3, 4]`.
2. `side_node_list(elem, side)` for an element in a pyramid block returns the
   global node numbers of that side (from the block's `connect` array), obeying
   the routine's existing documented contract: the list starts with the lowest
   numbered node and continues counter-clockwise with respect to the outward
   orientation; with `reverse=.true.` the order is with respect to the inward
   orientation (still starting at the lowest node). Side indices outside 1..5
   return a null pointer.
3. `side_set_node_list(n)` must handle side sets that reference pyramid
   elements, including side sets that mix pyramid, tet and hex elements from
   several element blocks. For each (element, side) entry it contributes that
   side's nodes, outward-oriented, in side-set order.
4. All of the above must work in meshes with multiple element blocks of
   different types (pyramid blocks may appear before or after other blocks),
   using the existing element-to-block lookup.

Also update the module's header documentation to list the pyramid types among
the recognized element types.

## Constraints

- Keep the public interface of `exodus_mesh_type` (type names, components,
  procedure names and argument lists) unchanged.
- The module must still compile on its own: it should continue to depend only
  on intrinsic modules (`iso_fortran_env`), as it does now.
- No internet access is available.
- Your work will be graded by a hidden automated check that you cannot read. It
  builds the module and exercises the three procedures above on in-memory
  meshes containing pyramid blocks (both spellings) mixed with tet and hex
  blocks, and also checks that existing tet/wedge/hex behaviour is preserved.
