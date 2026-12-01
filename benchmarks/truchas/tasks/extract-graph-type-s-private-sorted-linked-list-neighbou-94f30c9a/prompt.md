# Fix the memory leak in Truchas' `graph_type` by adding a reusable `INTEGER_SET` type

The original commit message was only: *"Memory leak fix; refs #173."*

## Background

`src/truchas/utilities/graph_type.F90` defines the `GRAPH` derived type. It is used to build a graph a little at a time and then return it in compressed adjacency (XADJ/ADJNCY) form. Each node's neighbours are stored in a private sorted linked-list type inside that module. That list code leaks memory: when a `GRAPH` object is deallocated, goes out of scope, or is re-initialised, some list nodes are never freed. You can see this with valgrind as "definitely/indirectly lost" blocks.

## What to do

### 1. New module `integer_set_type` (file `src/truchas/utilities/integer_set_type.F90`)

Create a new module named `integer_set_type` in a new file `src/truchas/utilities/integer_set_type.F90`. It must define a **public** derived type `INTEGER_SET`: a container of unique default-kind integers that keeps its values in increasing order. Requirements:

- **Default state.** A freshly declared object (no initialisation call) is the empty set.
- **Type-bound procedures.** All of these must be **elemental**, so that they work on scalar sets and on arrays of sets:
  - `IS_EMPTY()`: logical function, true if the set holds no values.
  - `SIZE()`: integer function, the number of values in the set.
  - `ADD(VALUE)`: subroutine that adds the integer `VALUE`. If the value is already present, the set does not change (no duplicates). Because it is elemental, `call sets%add(5)` (array of sets, scalar value) and `call sets%add([2,3])` (array of sets, conformable array of values, element-wise) must both work.
- **`COPY_TO_ARRAY(ARRAY)`**: type-bound subroutine, called as `call set%copy_to_array(array)`, where `ARRAY` is an `intent(inout)` rank-1 default integer array with at least `SET%SIZE()` elements. It writes the set's values in increasing order to `ARRAY(1:SET%SIZE())` and leaves all later elements unchanged.
- **Defined assignment** `ARRAY = SET`, where `ARRAY` is an `allocatable` rank-1 default integer array and `SET` is a scalar `TYPE(INTEGER_SET)`. Implement it as a type-bound generic `assignment(=)` so that it is available wherever the type is accessible. After the assignment, `ARRAY` is allocated with size exactly `SET%SIZE()` and holds the values in increasing order. The rules are:
  - If `ARRAY` is unallocated, it is allocated.
  - If `ARRAY` is allocated with the wrong size, it is reallocated.
  - If `ARRAY` already has the right size, its old contents are overwritten.
  - An empty set produces an allocated array of size 0.
- **Finalization / no leaks.** Scalar objects and array objects of this type must release all of their storage when they are deallocated or otherwise cease to exist. This covers local variables leaving scope, deallocated allocatable scalars or arrays, deallocated pointers, and `intent(out)` dummies. The choice of storage is up to you. A simple linked list with linear-search insertion is fine, because sets here are small.
- The module must be self-contained. It must not `use` any other Truchas module.

Register the new source file in the Truchas CMake source list for the utilities directory (`src/truchas/utilities/TruchasFiles.cmake`), next to `graph_type.F90`.

### 2. Refactor `graph_type` to use it

Remove the private linked-list types and their procedures from `graph_type.F90`. Store each node's neighbour set as an `INTEGER_SET`, so the module `use`s `integer_set_type`. Apart from that, `graph_type` should still depend only on the `f90_assert.fpp` `ASSERT` macro it already uses.

The public `GRAPH` interface and behaviour, as documented in the module header, must stay exactly the same:

- `INIT(N [,DIRECTED] [,SELF_EDGE])` (`this` is `intent(out)`). Calling `INIT` again on an object that is already in use resets it to a fresh N-node graph and must not leak the old neighbour data.
- `ADD_EDGE(FROM, TO)`, where `TO` is a scalar or a rank-1 array. In an undirected graph the reverse edge is added too. Self edges are silently ignored unless `SELF_EDGE=.true.`. Duplicate edges are stored only once.
- `ADD_CLIQUE(CLIQUE)`
- `GET_ADJACENCY(XADJ, ADJNCY)`: `XADJ` has size N+1 with `XADJ(1)=1`, and `ADJNCY(XADJ(j):XADJ(j+1)-1)` lists node j's neighbours in ascending order. For N=0 this returns `XADJ=[1]` and a size-0 `ADJNCY`.

Examples that must hold:

- `init(3)`, then `add_clique([3,2,1])`, `add_edge(1,[1,2,3])`, `add_edge(2,3)` gives `XADJ=[1,3,5,7]`, `ADJNCY=[2,3,1,3,1,2]`.
- `init(3,self_edge=.true.)`, then `add_clique([3,2])`, `add_edge(1,[2,3])`, `add_edge(2,3)` gives `XADJ=[1,3,6,9]`, `ADJNCY=[2,3,1,2,3,1,2,3]`.

After the change, a `GRAPH` object, whether local, allocatable or re-initialised, must not leak any memory.

## Grading

A hidden check that you cannot read grades your work. It compiles `integer_set_type.F90` and `graph_type.F90` with gfortran-11, together with a stub `f90_assert` routine, into unit-test programs. Those programs exercise everything above: the API, values, ordering, the defined-assignment edge cases, elemental use on arrays of sets, and GRAPH adjacency results for undirected, self-edge, directed and re-initialised graphs. It then runs them under `valgrind --leak-check=full`. Any definitely- or indirectly-lost memory, or any memory error, counts as failure. It also checks that the new file is registered in the CMake source list.

Note: the standard `/opt/truchas-tools/configure-truchas.sh` flow does not work on this older tree, because there is no `config/linux-gcc.cmake`. To test your work, compile the two modules directly with `gfortran-11 -cpp -I src/truchas/utilities` plus a small test program and a stub `f90_assert(file,line)` subroutine. `valgrind` is available.

There is no internet access.
