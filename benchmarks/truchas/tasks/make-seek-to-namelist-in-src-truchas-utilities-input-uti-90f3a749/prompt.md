# Support white space other than blanks (tabs) in namelist input

Truchas reads its input file as a series of Fortran namelist groups. Before it reads each group, it finds the start of that group with the utility subroutine `SEEK_TO_NAMELIST(UNIT, NML, FOUND [, IOSTAT])` in the `input_utilities` module (`src/truchas/utilities/input_utilities.F90`).

The routine looks for the next record whose first non-blank character is `&`, followed directly by the namelist name. The match is case-insensitive. If it finds such a record, it leaves the file positioned at that record so a namelist `READ` works, and sets `FOUND = .true.`.

The problem is that the routine treats only the blank character (`' '`) as white space. Users who indent their input files with **tab characters** (`achar(9)`) see their namelist groups silently not found. gfortran's own namelist reader handles tabs without trouble, so the bug is in the seek routine.

## Required behaviour

Change `seek_to_namelist` so that **blank and horizontal tab (ASCII 9) both count as white space**. A record now starts the namelist group `NML` when:

1. Its first character that is not white space (blank or tab) is `&`. Any mix of blanks and tabs may come before it.
2. The `&` is followed *immediately*, with no white space in between, by the namelist name. The comparison is case-insensitive.
3. The name ends at a delimiter: a blank, a **tab**, or the end of the record. For example, `&foo<TAB>x=1/`, `&foo<TAB>` (where the tab is the last character), and `<TAB>&Foo<TAB><TAB>x=3 /` must all match the namelist `foo`.

These records must still be rejected (when searching for `foo`):

- `& foo`, `&<TAB>foo`, `<TAB>&<TAB>foo`, `<TAB>& foo`: white space between the `&` and the name.
- `&foobar`, `<TAB>&foobar<TAB>x=1/`: a longer name.
- `<TAB>&fo<TAB>x=1/`: a shorter name.
- `<TAB>junk &foo x=1/`: the first non-white-space character is not `&`.
- `&&foo`, `&bar`, and so on, as before.

Records that are empty or contain only blanks and/or tabs are skipped.

Everything else must stay the same:

- The interface (argument list, types, intents, optional `IOSTAT`).
- Case-insensitivity.
- `IOSTAT = 0` on normal completion, including when the end of file is reached without a match (`FOUND = .false.`).
- After a successful match, the file is left positioned so the very next `READ(unit, nml=...)` reads that group.
- Repeated calls find successive matching groups, from the current position onward.
- All existing blank-only behaviour.

You do not need to support other control characters (CR, form feed, and so on).

Keep the fix inside the `input_utilities` module. The module may keep depending on `kinds` and `string_utilities`, but must not gain dependencies on other Truchas modules: the check compiles `kinds.F90`, `string_utilities.F90` and `input_utilities.F90` from `src/truchas/utilities/` on their own with gfortran. Update the routine's documentation comments to match the new behaviour.

## Notes

- There is no internet access.
- Your work will be graded by a hidden check that you cannot read. It writes small input files that mix blanks and tabs in the positions described above. It then calls `seek_to_namelist` repeatedly (with `IOSTAT` present and a mixed-case name such as `'foO'`), reads each group it finds with a namelist `READ`, and checks that exactly the expected groups are found, with the expected values, in the expected order.
