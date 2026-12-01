# Refactor Truchas signal handling (issues #145, #48)

Truchas currently catches POSIX signals with a small C file
(`src/truchas/drivers/signal.c`) plus a Fortran interface shim
(`src/truchas/drivers/signal_module.F90`, providing `SignalSet` /
`SignalInquire`). The driver's main cycle polls HUP, USR2 and URG through it.
Replace this with a self-contained pure-Fortran implementation and rewire the
driver.

## Requirements

### 1. New module `signal_handler` in `src/truchas/utilities/signal_handler.F90`

- Written in Fortran only, using `iso_c_binding` to call the C library's
  `signal()` function directly (the ANSI `signal` function is acceptable; Linux
  only is fine). No C source file.
- **Self-contained:** it must depend only on intrinsic modules (e.g.
  `iso_c_binding`), not on other Truchas modules, so it can be compiled on its
  own with `gfortran -cpp`.
- Public `integer(c_int), parameter` constants with the Linux signal numbers:
  `SIGHUP = 1`, `SIGUSR1 = 10`, `SIGUSR2 = 12`, `SIGURG = 23`.
- Public subroutine `init_signal_handler(signum)` with
  `integer(c_int), intent(in) :: signum`: registers a handler for that signal
  which, whenever the signal is received, sets a module-level logical flag
  associated with that signal to true. Must work for each of the four signals
  above. After the handler fires, it must remain in effect for subsequent
  deliveries of the same signal (on Linux/glibc `signal()` has BSD semantics,
  so this is what you get naturally).
- Public subroutine `read_signal(signum, sig_rcvd)` with
  `integer(c_int), intent(in) :: signum` and
  `logical, intent(out) :: sig_rcvd` (default logical kind): returns the
  current value of the flag for `signum` and then resets that flag to false.
  - Each of the four signals has its own independent flag; receiving one signal
    must not affect the others.
  - Flags start out false (nothing received yet, or only `init_signal_handler`
    called).
  - Multiple deliveries of a signal between reads just leave the flag true (one
    read returns true, the next returns false).
  - For any `signum` that is not one of the four supported signals,
    `read_signal` must return `.false.` without error.
- Add `utilities/signal_handler.F90` to the utilities source list in
  `src/truchas/utilities/TruchasFiles.cmake`.

### 2. Remove the old implementation

- Delete `src/truchas/drivers/signal.c` and `src/truchas/drivers/signal_module.F90`
  and remove all references to them from the CMake files.

### 3. Rewire `src/truchas/drivers/drivers.F90`

- Use the `signal_handler` module instead of `signal_module`.
- At startup (where `SignalSet` was called) register a handler for `SIGUSR2`
  only, via `init_signal_handler(SIGUSR2)`.
- In the main cycle loop, replace the `SignalInquire` polling: call
  `read_signal(SIGUSR2, ...)` each cycle; if any process has received the signal
  (use the existing global-any reduction), log an informational message, write
  the time-step data (as the old URG branch did), and exit the main cycle.
  HUP and URG are no longer handled.

## Notes

- Note that the full Truchas CMake configure may not work in this environment
  for this older tree; the module will be compiled standalone with gfortran.
- There is no internet access.
- Your work will be graded by a hidden check you cannot read. It compiles your
  `signal_handler.F90` on its own, links a test program that sends signals to
  its own process (`raise`) and checks the `read_signal` behaviour described
  above. It also checks that the old files are gone and unreferenced, that the
  new file is in the utilities source list, and that `drivers.F90` registers
  and polls `SIGUSR2` through the new module.
