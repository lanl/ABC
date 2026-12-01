# Add an iterator to `INTEGER_SET` (`integer_set_type.F90`)

The Truchas module `integer_set_type` (file `src/truchas/utilities/integer_set_type.F90`)
provides `INTEGER_SET`, a container of unique integers stored in increasing order
(add, size, is_empty, defined assignment to an allocatable rank-1 integer array,
`copy_to_array`, elemental use, finalization). It currently offers no way to walk
the elements one at a time without copying them into an array.

Add a forward iterator, `INTEGER_SET_ITERATOR`, to this module.

## Required interface

1. A new **public** derived type `integer_set_iterator` exported from module
   `integer_set_type`. Its internals should be private. A variable of this type
   declared without any initialization must already report `at_end()` as true.
2. A new type-bound **function** on `integer_set`:
   - `set%begin()` — returns a `type(integer_set_iterator)` positioned at the
     first (smallest) element of the set. It must be callable on a set that is
     `intent(in)` (it must not modify the set). For an empty set, the returned
     iterator is immediately at end.
3. Type-bound procedures on `integer_set_iterator`:
   - `call iter%next` — subroutine (no arguments besides the iterator) that
     advances to the next larger element. Calling it when the iterator is
     already at end must be safe and leave it at end (repeatable).
   - `iter%at_end()` — logical function; true once the iterator has gone past
     the last element of the set (and for an empty set / uninitialised iterator).
     Must be callable on an `intent(in)` iterator.
   - `iter%value()` — integer function returning the value of the current
     element (behaviour when at end is unspecified). Must be callable on an
     `intent(in)` iterator and must not advance the iterator.

## Semantics

- Starting from `begin()` and repeatedly calling `next` until `at_end()`, every
  element of the set is visited exactly once, in strictly increasing order
  (the same order as produced by the array assignment `array = set`).
- Ordinary intrinsic assignment between iterators (`it2 = it`) yields an
  independent copy at the same position; advancing one does not move the other.
  Multiple iterators over the same set may coexist independently.
- Works on elements of arrays of sets (e.g. `sets(2)%begin()`).
- All existing `INTEGER_SET` behaviour must remain unchanged. In addition, the
  defined assignment of an empty set to an allocatable array must give a
  zero-size array.
- Keep the module standard Fortran 2008 and self-contained (it must still
  compile on its own with gfortran).

Usage example:

```fortran
use integer_set_type
type(integer_set) :: s
type(integer_set_iterator) :: it
call s%add(3); call s%add(1); call s%add(2)
it = s%begin()
do while (.not.it%at_end())
  print *, it%value()   ! prints 1, 2, 3
  call it%next
end do
```

You are encouraged to extend the existing unit test
`src/truchas/utilities/Test/test_integer_set_type.F90` to cover the iterator;
that test program must keep passing.

## Constraints

- No internet access is available.
- Your work will be graded by a hidden automated check that you cannot read.
  It compiles the module with gfortran and exercises the interface and
  semantics described above, plus the existing set API.
