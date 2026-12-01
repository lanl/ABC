# Truchas: write a solid-fraction plot file for each phase change (issue #480)

## Background

In Truchas, a multi-phase material is a sequence of phases ordered from low to
high temperature, with a phase change between each adjacent pair. Each phase
change has a solidus temperature `T_sol`, a liquidus temperature `T_liq`, and a
solid-fraction function `f_s(T)`. That function is either the built-in smooth
model (from `SOLIDUS_TEMP`/`LIQUIDUS_TEMP`) or a user table
(`SOLID_FRAC_TABLE`). `f_s = 1` for `T <= T_sol` and `f_s = 0` for `T >= T_liq`.
Users can't currently see the `f_s(T)` curve Truchas actually uses. Add a
diagnostic: **for each phase change, write a 2-column data file of solid
fraction vs. temperature** that can be loaded into any plotting tool.

## Required behaviour

1. **When:** the files are written while the material database is loaded, i.e.
   during `load_material_database` (module `material_factory`,
   `src/truchas/materials/material_factory.F90`). Every file must exist once that
   routine returns successfully. Nothing else (input parsing, mesh setup,
   time stepping) has to run first.
2. **Which materials:** every multi-phase material in the database. A material
   with `N` phases has `N-1` phase changes and must produce exactly `N-1` files.
   Single-phase materials produce no file.
3. **Where / file name:** the file goes in the run's output directory. This is
   the character variable `output_dir` from module `truchas_env`. It already ends
   with `/`, and can be prepended directly after trimming trailing blanks. Read it
   when the files are written; do not cache it earlier. The file name is
   `<low-temperature phase name>-frac.dat`, where the low-temperature phase is the
   lower phase of that phase change. Replace **every** blank in the name with an
   underscore, one for one. Examples:
   - phase change `solid` → `liquid` gives `solid-frac.dat`
   - low phase `alpha  beta` (two blanks) gives `alpha__beta-frac.dat`

   No other files named `*-frac.dat` may be written.
4. **Parallel:** only the I/O process writes files (the `is_IOP` flag used across
   the code). Other MPI ranks write nothing.
5. **Contents:**
   - Plain text, exactly **101 data lines**, `j = 0, 1, …, 100`.
   - Each line holds two numbers separated by whitespace: the temperature
     `T_j = T_sol + j*(T_liq - T_sol)/100`, then that phase change's solid
     fraction `f_s(T_j)`, as computed by its existing solid-fraction function.
     So the first line is `(T_sol, 1)` and the last is `(T_liq, 0)`.
   - Use any standard Fortran real format (e.g. `ES` or `F` edit descriptors)
     with at least 6 significant digits. Expected accuracy: temperatures within a
     relative error of 1e-5; solid fractions within `max(2e-6, 1e-5*|f_s|)`.
   - No header is needed. Lines starting with `#` and blank lines are ignored.
   - Tabular phase changes must also work. Use the solidus and liquidus
     temperatures the model reports, i.e. the ends of the table, and sample its
     own (smoothed) `f_s`.
6. Loading the database must still succeed and behave as before in every other
   way.

## Environment notes

- The third-party library stack in this container (notably Petaca) is newer
  than this revision of Truchas expects. **The full application cannot be
  configured or built here.** This is unrelated to the task. One example of the
  mismatch: the installed `parameter_list` type has no `name()` method, which the
  material factory calls in two error messages. The hidden check handles that.
- The hidden check compiles the materials subsystem **standalone**. It takes the
  Fortran modules transitively `use`d by `material_factory`,
  `phase_change_factory`, `parallel_communication`, `truchas_env` and
  `truchas_logging_services`, builds them with `gfortran-11` via `mpifort` against
  PGSLib and the installed TPLs, and links them into a small driver. The driver
  builds a parameter list of materials in memory, calls
  `load_material_database` on 2 MPI ranks, and inspects the files. **Your change
  must not make these modules depend on heavier subsystems** such as meshes,
  solvers, physics drivers or HDF5 output. Using what the code already has for
  the output directory, the I/O-process flag and logging is fine.
- To compile-check individual files, use something like
  `OMPI_FC=gfortran-11 mpifort -cpp -ffree-line-length-none -c ...`.
- There is **no internet access**.
- Your work will be graded by a **hidden check you cannot read**. It tests the
  behaviour described above.
