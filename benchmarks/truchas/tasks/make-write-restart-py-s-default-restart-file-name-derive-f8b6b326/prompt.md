# Write restart file to current directory

Truchas ships a Python utility, `write-restart.py` (source template:
`src/python/bin/write-restart.py.in`), that builds a Truchas restart file from
an H5 output dump:

```
write-restart.py [-l] [-n N] [-o FILE] [-m MESH] [-s FLOAT] H5FILE
```

## The bug

When `-o` is **not** given, the script derives a default output name from the
H5 file name, but it keeps the H5 file's directory. As a result, running e.g.

```
cd /some/workdir
write-restart.py -n 20 /path/to/results/run1.h5
```

writes `/path/to/results/run1.restart.20` next to the H5 dump instead of in the
directory the user is working in.

## Required behaviour

- With no `-o`, the restart file must be written to the **current working
  directory** of the process, named `<stem>.restart.<N>`, where `<stem>` is the
  *basename* of `H5FILE` with only its final extension removed (e.g.
  `run1.h5` -> `run1`, `my.case.h5` -> `my.case`) and `<N>` is the cycle used
  (the `-n` value, or the last available cycle if `-n` is omitted). This must
  hold whether `H5FILE` is given as an absolute or a relative path (e.g.
  `../data/run1.h5`). Nothing must be written into the H5 file's directory.
- With `-o FILE`, behaviour is unchanged: the restart file is written exactly at
  `FILE` (relative paths resolved against the current directory, absolute paths
  used as-is), and a missing parent directory of `FILE` is still created.
- `-l` still only lists cycles and writes no file.
- Do not change the restart file contents or the other options.

## Notes

- There is no internet access.
- Your work will be graded by a hidden automated check you cannot read; it runs
  the script from various working directories against H5 files located
  elsewhere and inspects where the restart file is created.
