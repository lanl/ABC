# Fix modified restart data assignment error

Truchas ships a Python package (`src/python/truchas/`) used to post-process
Truchas HDF5 output and to build *modified restarts*: a user loads an output
file into a `TruchasData` object, overwrites some fields in memory, and writes
a restart file from the modified data.

The method

```python
TruchasData.assign_value_block(series_id, field_name, blockid, value)
```

is supposed to assign `value` to the field `field_name` of series `series_id`,
but only in cells whose element block ID (as returned by `self.blockid()`)
equals `blockid`. The result is stored as the user-modified copy of the field
(so later `field(series_id, field_name)` calls return it).

## The bug

Assigning a per-component vector inside a block fails. For example, with a
two-material problem the `VOF` field has shape `(ncell, 2)`, and

```python
tdata.assign_value_block(sid, "VOF", 1, [0, 1])
```

should make every cell of block 1 have volume fractions `[0, 1]`. Instead it
raises a NumPy broadcasting error (`operands could not be broadcast together
...`). Fix this.

## Required behaviour

Keep the public signature unchanged. After the fix:

1. **Vector value on a multi-component cell field.** When the field is 2-D with
   shape `(ncell, ncomp)` and `value` is a Python `list` of length `ncomp`
   (`ncomp >= 2`; any ncomp, not just 2), every row `i` with
   `blockid()[i] == blockid` becomes exactly `value`; all other rows are left
   bit-for-bit unchanged. Values may be ints or floats.
2. **Repeated calls compose.** Calling it for one block and then another block
   on the same field leaves both assignments in place (each call builds on the
   currently stored/modified field). Other fields are unaffected.
3. **Block absent.** If no cell has the given block ID, the field is unchanged
   (no error).
4. **Existing behaviour must keep working** for 1-D cell fields of shape
   `(ncell,)` (e.g. `Z_TEMP`, `Z_RHO`):
   - a scalar `value` (int or float) is written to the cells of the block,
     other cells unchanged;
   - a per-cell array `value` of shape `(ncell,)` (e.g. a column of the cell
     centroids) writes `value[i]` into cell `i` for cells of the block, other
     cells unchanged.

Cell ordering is the one exposed by `TruchasData` itself (i.e. `field()` and
`blockid()` are consistent with each other; don't add any extra remapping).

## Notes / constraints

- `scipy` and the compiled `fortran_write` extension are not installed in this
  environment, so `TruchasData.py` cannot be imported as-is here. The module's
  existing `sp.` calls are the NumPy-compatible top-level functions (`where`,
  `array`, `zeros`, ...); the hidden check supplies a `scipy` module that is an
  alias for NumPy's top-level namespace, plus a dummy `fortran_write`, and
  builds a small synthetic HDF5 file with `h5py`. Do not add new third-party
  dependencies or rely on scipy-only submodules in this method.
- You do not need to build the Fortran code for this task.
- There is no internet access.
- Your solution will be graded by a hidden automated check that you cannot
  read. It exercises the behaviours listed above.
