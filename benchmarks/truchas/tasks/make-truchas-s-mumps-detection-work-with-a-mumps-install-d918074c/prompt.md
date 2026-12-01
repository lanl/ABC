# Make Truchas's MUMPS CMake configuration work with non-CMake MUMPS installations

Truchas can optionally be built with the MUMPS direct solver library
(CMake option `-D USE_MUMPS=ON`, default OFF; it enables e.g.
`solver_type = 'mumps'` in the `FDME_SOLVER` namelist). Currently this only works when
the MUMPS installation provides a CMake package-config file
(`MUMPSConfig.cmake` and its `MUMPS-targets*.cmake`). Some installations — notably
Spack's MUMPS build — don't set up a CMake config file at all; they install only
the headers (`dmumps_struc.h`, `zmumps_struc.h`, ...) and the libraries
(`libdmumps`, `libzmumps`, `libmumps_common`, ...) under an ordinary prefix. Against such an
installation, configuring Truchas with `USE_MUMPS=ON` currently fails.

Fix the Truchas CMake configuration so that MUMPS is found and used whether or not
the installation ships CMake config files.

## Requirements

1. With `-D USE_MUMPS=ON`, and a MUMPS install found via `CMAKE_PREFIX_PATH`
   that has **no** MUMPS CMake package files, Truchas must configure, generate,
   and build completely. The project already has its own MUMPS find module in its
   CMake module path, so use it for this case.
2. The rest of the build links against the imported targets `MUMPS::DMUMPS`
   (double-precision real MUMPS, `libdmumps`) and `MUMPS::ZMUMPS` (double-precision
   complex MUMPS, `libzmumps`). These are the names the upstream MUMPS config
   package defines. When MUMPS is found without a config package, both targets must
   still exist, and each must refer to its own library, with the MUMPS include
   directory on its interface. Then the resulting Truchas executable links to both
   libraries and runs. Keep requiring MUMPS version 5.7 or newer.
3. The resulting build must work. Running a Truchas problem that uses
   the MUMPS solver (for example the `test/waveguide/wg1.inp` microwave problem
   with `solver_type = 'mumps'` in its `FDME_SOLVER` namelist, run on 2 MPI ranks)
   must terminate normally and give the same field as the minres-based golden output
   in `test/waveguide/wg1_golden`, to direct-solver accuracy (relative max
   difference of `|E|` well below 1e-6).
4. No regression: configuring and building with `USE_MUMPS=ON` against a MUMPS
   installation that *does* provide `MUMPSConfig.cmake` must keep working.
5. Builds with `USE_MUMPS=OFF` (the default) must be unaffected.

## Environment notes

- The prebuilt third-party library prefix is `/opt/truchas-tpl` (it contains MUMPS
  5.7.3 *with* CMake config files under `/opt/truchas-tpl/cmake`). To reproduce the
  failing scenario, use a copy or symlink view of that prefix with the
  `MUMPS*.cmake` package files (and the prefix's `FindMUMPS.cmake`) removed and point `TRUCHAS_TPL_DIR` at it.
- Helper scripts: `/opt/truchas-tools/configure-truchas.sh Release` (it passes
  `-D USE_MUMPS=OFF`; afterwards re-run `cmake -S <src> -B "$TRUCHAS_BUILD_DIR" -D USE_MUMPS=ON`),
  `/opt/truchas-tools/build-truchas.sh`, `/opt/truchas-tools/test-truchas.sh -R <regex>`.
  They honour `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`,
  and `TRUCHAS_TPL_DIR`. A full build takes only a few seconds.
- There is no internet access. Do not try to download or install anything.
- Your work will be graded by a hidden automated check you cannot see. It
  configures and builds your tree with `USE_MUMPS=ON` both with and without the MUMPS
  CMake config files, then runs a MUMPS-solver problem as described above.
