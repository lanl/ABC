**Always configure before building.** The configure step writes the CMake cache
into the build directory; the build and test commands both fail with a clear
message if it has not been run.

**The build is parallel by default.** `build-truchas.sh` invokes
`cmake --build --parallel $BUILD_JOBS`, defaulting to all online CPUs. Use that
script rather than invoking `cmake --build` or `ninja` directly; a serial build is
what makes a build feel expensive, and is the usual cause of a wildly pessimistic
impression of build cost. `ccache` is configured, so rebuilds after a small edit
are much faster than the first build.

**Build one target when you can.** `build-truchas.sh` forwards its arguments to
`cmake --build`, so `--target <name>` works. Compiling a single module or unit-test
executable is far cheaper than linking the full application, and is often enough to
answer whether a change compiles and behaves.

**Selecting tests.** `test-truchas.sh` forwards arguments to `ctest`, so `-R
<regex>` selects by name and `-E <regex>` excludes. To discover what exists:

```
/opt/truchas-tools/test-truchas.sh -N                 # list without running
/opt/truchas-tools/test-truchas.sh -R <regex> -N      # list what a regex matches
```

Listing first is worth the few seconds: a regex that silently matches nothing
otherwise looks exactly like a passing run.

**Test flavours differ in cost.** Unit-test executables for mesh, function, and
material modules are quick. Regression tests run a short simulation and compare
fields, so they take longer but exercise real physics. Prefer the most targeted
test that genuinely covers the change.

**Verbose output when diagnosing.** `TEST_JOBS=1 test-truchas.sh -R <name> -VV`
runs one test serially with full output, which is the readable way to see why a
comparison failed.

**Environment.** `TRUCHAS_SOURCE_DIR`, `TRUCHAS_BUILD_DIR`, `TRUCHAS_INSTALL_DIR`,
and `TRUCHAS_TPL_DIR` are already set for you. The third-party library stack is
prebuilt at `/opt/truchas-tpl`; there is no need — and no network — to install
anything.
