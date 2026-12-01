# Port Truchas to Petaca v23.12

The Truchas source tree in your workspace (`/workspace/truchas`, if the workspace root is not itself the Truchas checkout) no longer builds against the Petaca library installed in this container, which is **Petaca v23.12** (installed under `$TRUCHAS_TPL_DIR`, default `/opt/truchas-tpl`; its Fortran module files, e.g. `parameter_list_type.mod`, are in `$TRUCHAS_TPL_DIR/lib`, and the Petaca sources it was built from are under `/opt/build/truchas-tpl/petaca/src/petaca`).

Make the changes to Truchas required by Petaca v23.12 so that the whole project compiles and links again.

## Background

Petaca v23.12 changed the `parameter_list` API (module `parameter_list_type`) in ways that break existing Truchas call sites. Among the changes you will encounter:

- The `parameter_list` type-bound procedures `name()` and `set_name()` no longer exist; a parameter list now carries a *path* instead, accessed through `path()` and `set_path()`. Note that this concerns the `parameter_list` type itself; check the installed interface for which bindings of other types in the module (such as the iterator) still exist before changing their uses.
- The generic `get()` no longer accepts the default value as a positional argument; it must be supplied by keyword (`default=`).

Use the compiler diagnostics and the installed Petaca interface/source to find and fix every affected call site. The port must be behaviour-preserving: parameter values, defaults, and the meaning of each call must be unchanged (where a list's name was previously used, e.g. in error-message context strings, use its path).

## Requirements

- A Release configure and full build of everything in the project (the `truchas` executable, the RadE tools such as `genre`/`vizre`/`cmpre`, all libraries and all unit-test executables) must succeed:
  ```
  /opt/truchas-tools/configure-truchas.sh Release
  /opt/truchas-tools/build-truchas.sh
  ```
  (These use `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`, `TRUCHAS_TPL_DIR` from the environment; set `TRUCHAS_SOURCE_DIR` to your Truchas tree if needed.)
- Fix the Truchas sources only. Do not modify, replace, or rebuild Petaca or any other third-party library, and do not change the build configuration to work around the incompatibility; the built executables must link against the installed `$TRUCHAS_TPL_DIR/lib/libpetaca.so`.
- Do not remove or disable any targets or tests. The full ctest suite (`/opt/truchas-tools/test-truchas.sh`) must pass.

## Constraints

- There is no internet access.
- Your result will be graded by a hidden check that you cannot read. It configures and builds your tree from scratch, checks the executables link the installed Petaca, and runs the full regression/unit test suite.
