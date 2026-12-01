# Truchas: let THERMAL_SOURCE functions depend on temperature

## Background

Truchas's `THERMAL_SOURCE` namelist defines extra volumetric heat sources (power
per unit volume) for the heat-transfer equation. It supports two forms:

1. **Cell-set form**: `q(t,x) = f(t,x,y,z) * chi_S(x)`. `S` is the union of the
   mesh cell sets listed in `cell_set_ids`. `f` is either a constant (`source`)
   or a `FUNCTION` namelist named by `source_func`, evaluated with arguments
   `(t, x, y, z)`. Here `(x, y, z)` is the cell centroid.
2. **Data-file form**: `q(t,x) = A(t) * sum_j q_j chi_j(x)`. The per-cell values
   `q_j` come from `data_file`, and `A(t)` is `prefactor` / `prefactor_func`.

Right now the cell-set form can't depend on the solution. Also, the
heat-transfer model only uses one of the two source kinds: the data-file kind.
Cell-set (`cell_set_ids`) sources are read and reported, but they don't get
into the heat equation.

## What to implement

Change `THERMAL_SOURCE` so the user function may depend on **temperature**:

* The `source_func` function of a cell-set source is now a function of
  **`(t, x, y, z, T)`**, in that argument order:
  * `t` is the time.
  * `x, y, z` are the coordinates of the cell centroid. Use the convention
    Truchas already uses here: the arithmetic mean of the cell's node
    coordinates.
  * `T` is the **current temperature of that cell**.

  So `q = f(t, x, y, z, T) * chi_S(x)`.
* A constant `source` value keeps working, and so do functions that ignore some
  arguments. For example, a polynomial with exponents only in `t` and `x` stays
  valid, following the usual FUNCTION-namelist rule that trailing unused
  variables may be omitted.
* The heat-transfer residual has to evaluate these sources with the cell
  temperatures of the state being evaluated, every time the residual is
  computed. Do this in **both** heat-transfer model implementations: the
  standard HTSD heat/species model and the FHT model used for flow with
  transient void.
* Cell-set sources and data-file sources must be **summable**. If an input has
  both kinds, the heat equation gets the sum of all of them. Cell-set sources on
  disjoint cell sets add up as before.
* Update the reference manual entry for `THERMAL_SOURCE` / `source_func`
  (`doc/reference-manual/THERMAL_SOURCE_Namelist/index.rst`) to say the function
  is of `(t,x,y,z,T)` and the source form is `f(t,x,T) chi_S(x)`.

### Required programming interface (graded directly)

The cell-set source is implemented by the derived type `scalar_cell_func2`
(module `scalar_cell_func2_type`, in `src/truchas/mesh_functions/`). The hidden
check is a small Fortran program that links against `libtruchas` and uses this
type directly, so its interface must be exactly the following:

* `call src%init(mesh)`: unchanged. `mesh` is a `type(unstr_mesh)` object
  (e.g. obtained from `mesh_manager`'s `unstr_mesh_ptr`).
* `call src%add(f, setids, stat, errmsg)`: unchanged. `f` is a
  `class(scalar_func), allocatable` and `setids` is an integer array of cell set
  IDs. Different `add` calls use disjoint cell sets.
* `call src%assemble`: unchanged.
* **`call src%compute(t, temp)`**: new signature. `t` is `real(r8)` and `temp`
  is a `real(r8)` rank-1 array of cell temperatures, indexed like the mesh's
  cells, with size `mesh%ncell`. After the call, `src%value(j)` must equal
  `f(t, xc_j, yc_j, zc_j, temp(j))` for every on-process cell `j` in a set
  passed to `add`, where `f` is the function given for that cell's set. The
  match should be within normal floating-point round-off (the check uses a
  relative tolerance of 1e-10).
* `value` stays a public `real(r8), allocatable :: value(:)` component that the
  caller can read.

Behaviour the check exercises:

* Calling `compute` again with the **same `t` but a different `temp` array** must
  return values for the new temperatures. Results must never be cached on `t`
  alone.
* Calling `compute` with a different `t` must give values for the new time.
* Functions that ignore `T`, both constant functions and functions of `(t,x)`
  only, must still give correct values on every call.
* The check allocates `src%value` itself, with size `mesh%ncell`, after
  `assemble` and before the first `compute`. `compute` must then work with that
  pre-allocated array. In normal Truchas use nothing pre-allocates `value`, so
  `compute` must also work (allocating as needed) when `value` isn't allocated.
* Values of cells outside every cell set are not checked.

The data-file source type (`scalar_cell_func1`) keeps its existing interface,
`compute(t)`. How you combine the two kinds of source inside the heat-transfer
models is up to you.

### No regressions

The existing heat-transfer regression tests must still pass.

## Building and testing

The environment is already set up. Configure, build and run tests with:

```
/opt/truchas-tools/configure-truchas.sh Release
/opt/truchas-tools/build-truchas.sh
/opt/truchas-tools/test-truchas.sh -R '<regex>'      # ctest selection; -N lists tests
```

`TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR` and
`TRUCHAS_TPL_DIR` are preset. A full build takes about ten seconds. The Truchas
executable is `$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu`, and you can
run it on an input deck with `mpiexec -n 1 <exe> -f deck.inp`. In this container,
use `nlk_preconditioner = 'SSOR'` in `DIFFUSION_SOLVER` for any decks you write.

## Constraints

* There is **no internet access**. Don't try to download packages or clone
  repositories.
* Your work is graded by a **hidden automated check that you cannot read**. It
  builds your tree, compiles and runs a unit-level program against the interface
  above on a small two-cell-set mesh, and reruns some existing heat-transfer
  regression tests.
