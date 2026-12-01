# Add a volume-fraction option for PROBE output in Truchas

The Truchas source tree is in your working directory. Truchas's `PROBE`
namelist records one solution quantity at a fixed point at every time step and
writes it to a text file. The file has a few `#` comment header lines, then one
row per step: the time, then the value(s). The namelist's `data` keyword
currently accepts `"temperature"`, `"enthalpy"`, `"pressure"` and `"velocity"`.

## What to implement

Add a new `data` option for PROBE namelists:

```
data = 'vol-frac-<name>'
```

It records the **cell-centered volume fraction** of the material or phase
called `<name>`, taken from the cell whose centroid is nearest the probe
coordinate. This is the same cell selection the other cell-centered probe
quantities already use. Each output row should hold the time and one scalar
value, so the file has two numeric columns.

How `<name>` is resolved:

- The `vol-frac-` prefix is matched like the existing `data` values (they are
  case-insensitive). The part after the prefix is a material or phase name, as
  given in the `MATERIAL`/`PHASE` namelists and in `PHYSICS%materials`. It is
  compared exactly.
- If `<name>` is a **material** in the simulation, report the material's total
  volume fraction in that cell. This is the **sum of the volume fractions of
  all the phases of that material**. For example, with a material `stuff` that
  has phases `solid` and `liquid`, `vol-frac-stuff` is
  `vol-frac-solid + vol-frac-liquid`, and it stays constant as the material
  changes phase.
- Otherwise, if `<name>` is a **phase** of some material, report that single
  phase's volume fraction in the cell.
- The reserved name `VOID` must work when `VOID` is listed in
  `PHYSICS%materials`. `vol-frac-VOID` gives the void volume fraction of the
  cell.
- If `<name>` matches no material and no phase, keep the existing behaviour for
  an unrecognized `data` value: probe initialization fails and Truchas
  terminates with a fatal error saying the probe data type `"..."` is
  `not available`. Do not quietly write zeros.

The values must match the volume fractions Truchas holds for that cell at each
step. In particular, at every output time they must equal (to round-off) the
corresponding entries of the cell `VOF` field written to the `.h5` output.
Several probes with different `vol-frac-*` names (and other data types) may be
used in one input file.

Also update the PROBE namelist entry in the reference manual
(`doc/reference-manual/PROBE_Namelist/index.rst`) to document the new option.

## Environment notes

- There is **no internet access**. Do not try to download or install anything.
- The solution will be graded by a **hidden automated check** that you cannot
  read. It builds Truchas from your tree and runs small heat-transfer input
  decks with several `vol-frac-<name>` probes. Those decks use a two-phase
  material, a single-phase material, and `VOID`. The check compares the probe
  values against the `VOF` output field, and it also checks that an unknown
  name is rejected as described above.
- Build commands (run configure first):
  `/opt/truchas-tools/configure-truchas.sh Release`, then
  `/opt/truchas-tools/build-truchas.sh` (extra arguments go to
  `cmake --build`, e.g. `--target truchas_exe`). The executable is
  `$TRUCHAS_BUILD_DIR/src/truchas/t-linux.x86_64.gnu`. Run it as
  `mpiexec -n 1 <exe> -o:<outdir> <file>.inp`. Configure/build read the source
  tree from `$TRUCHAS_SOURCE_DIR`; set it to the tree you are editing.
- The prebuilt third-party library in this container (petaca) is newer than the
  one this tree expects. As a result, a handful of files unrelated to this task
  fail to compile: uses of `params%name()`/`plist%name()` (now `%path()`),
  `%set_name(` (now `%set_path(`), and two positional-default `params%get`
  calls in `flow/algebraic_turb_model_type.F90` (now need `default=`). You may
  patch these locally so you can build and test. The grader applies equivalent
  compatibility fixes itself, so they are not part of the task. Also, the
  `hypre_amg` preconditioner does not work at run time in this container. Use
  `nlk_preconditioner = 'ssor'` in any `DIFFUSION_SOLVER` test decks you write.
