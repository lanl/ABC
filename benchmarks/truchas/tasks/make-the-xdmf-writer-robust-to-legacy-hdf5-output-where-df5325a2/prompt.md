# Appropriately parse the field name when generating XDMF

Truchas ships a post-processing utility, `src/python/bin/write-xdmf.py.in` (installed as
`write-xdmf.py`), that reads a Truchas HDF5 output file and writes an XDMF (`.xmf`) file
next to it describing the mesh and every time-series field, so the data can be opened in
ParaView/VisIt. It is run as `python3 write-xdmf.py <file>.h5` and writes `<file>.xmf`.

## The bug

For each 1-D (scalar) field dataset in a series group, the writer reads the dataset's
`FIELDNAME` HDF5 attribute to obtain the field's display name. It currently assumes that
attribute is always a scalar byte string. That is true for recent Truchas output, but
not for older dumps, and on those files the script crashes instead of producing XDMF:

1. **Older dumps** store `FIELDNAME` as a **length-1 array containing the byte string**
   (h5py reads it back as a 1-element `numpy.ndarray` of `bytes`, e.g.
   `array([b'Enthalpy'], dtype='|S8')`).
2. **Some 1-D datasets have no `FIELDNAME` attribute at all.**

## Required behaviour

Make scalar-field name extraction handle all three cases:

- `FIELDNAME` is a scalar byte string (current format) → use the decoded string
  (unchanged behaviour), e.g. `b'Temperature'` → `Temperature`.
- `FIELDNAME` is a length-1 array of a byte string (legacy format) → use the decoded
  string of its single element, e.g. `[b'Enthalpy']` → `Enthalpy`.
- `FIELDNAME` is absent → use the dataset's basename (the last component of its HDF5
  path), e.g. dataset `.../Series 1/Z_RHO` → `Z_RHO`. This is the same naming rule the
  script already uses for 2-D fields.

The resulting name must be used, as before, for both the `Name` of the field's XDMF
`<Attribute>` element and the `Name` of its `<DataItem>`.

Everything else about the generated XDMF must stay as it is: scalar attributes still
have `AttributeType="Scalar"`, the `Center` still comes from the `FIELDTYPE` attribute
(e.g. `CELL` → `Cell`, `NODE` → `Node`), datasets lacking `FIELDTYPE` are still skipped,
and the 2-D vector/matrix handling (including the per-column `FIELDNAME1`, `FIELDNAME2`,
... hyperslab scalars for matrices) is unchanged. The script must keep running with only
the Python packages it already relies on (`numpy`/`h5py`), and must keep working on
current-format files.

## Notes

- There is no internet access; you cannot install packages.
- Your work will be graded by a hidden automated check that you cannot read. It runs
  the script on synthetic HDF5 files mixing all of the cases above and inspects the
  generated XDMF.
