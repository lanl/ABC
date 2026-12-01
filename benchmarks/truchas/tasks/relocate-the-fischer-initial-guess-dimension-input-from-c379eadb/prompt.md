# Truchas: move `fischer_history` to `fischer_dim` in the FLOW namelist (and make it actually work)

## Background

Truchas's incompressible flow solver (`src/truchas/flow/`) runs a pressure
projection step every time step. Each pressure Poisson solve starts from an
initial guess built with **Fischer's method**: the solver keeps a small
subspace of previous solutions/right-hand sides (orthonormalized in the
A-norm) and projects the new right-hand side onto it to get the starting
iterate. The **dimension** of that subspace (how many previous solutions are
kept) is a tunable. The built-in default is **6**, and a dimension of **0**
turns the Fischer initial guess off (the solve starts from zero).

Right now the dimension can be supplied as `FISCHER_HISTORY` in the
`FLOW_CORRECTOR` namelist, but this is broken (upstream issue #262): the value
the user gives never reaches the Fischer initial-guess object, so the solver
always uses the default of 6 whatever the input says.

## What to do

Commit summary from the original author: *"Move fischer_history to fischer_dim
in FLOW namelist. This also fixes #262. The input value is now used."*

Specifically:

1. **New input variable `FISCHER_DIM` in the `FLOW` namelist.**
   - Type: integer.
   - Meaning: the dimension of the Fischer initial-guess subspace used by the
     pressure projection solve.
   - Default: if not given, behaviour must be **identical** to the existing
     built-in default dimension of 6. (So `fischer_dim = 6` and leaving it
     out must give exactly the same results.)
   - `fischer_dim = 0` must disable the Fischer initial guess.
   - Valid range: `fischer_dim >= 0`. A negative value is a **fatal input
     error**: Truchas must abort with a fatal message during input processing
     instead of running the simulation. The wording of the message is up to you.
   - Read it, broadcast it, and validate it the same way the other `FLOW`
     namelist variables are handled.

2. **Remove `FISCHER_HISTORY` from the `FLOW_CORRECTOR` namelist.** It must
   no longer be accepted. A deck that sets `fischer_history` in
   `&FLOW_CORRECTOR` should fail to read, just as any unknown variable in that
   namelist does today (fatal error reading the namelist). Everything else in
   `FLOW_CORRECTOR` stays the same.

3. **Fix the plumbing so the value is really used.** The `fischer_dim` value
   from the input deck must actually decide the subspace dimension the
   projection's Fischer initial guess uses. Different values (for example 0,
   1, 3, 6) must therefore produce different pressure-solve iteration
   histories on a typical flow problem, and 6 must match the default.

Do not change the Fischer algorithm itself, the pressure solver settings, or
the existing `projection solve: ...` diagnostic lines written to the
simulation log for each pressure solve. Other `FLOW`/`FLOW_CORRECTOR`
variables must keep working as before.

## How the result is graded

A hidden check you cannot read builds the Truchas executable from your tree
and runs short serial (1-rank) viscous flow simulations (a 2-D pressure-driven
pipe-flow problem like `test/pipe-flow/pipe-flow-1a.inp`) with these input
variants:

- no `fischer_dim`, and `fischer_dim` = 0, 1, 3, 6 in `&FLOW`: every run must
  finish normally. The per-solve projection iteration counts (from the
  `projection solve:` log lines) for `fischer_dim = 6` must equal the
  default run's, and the 0, 1 and 3 runs must each differ from the default
  and from one another (proof that the input value is used).
- `fischer_dim = -1` in `&FLOW`: the run must not finish normally and must
  exit with a non-zero status.
- `fischer_history = 3` in `&FLOW_CORRECTOR` (and no `fischer_dim`): the run
  must not finish normally and must exit with a non-zero status.

## Building and running in this environment

There is **no internet access**.

The source tree is from 2018, and the image's compiler and third-party
libraries (gfortran-11, HDF5 1.14, HYPRE 2.31, Python 3) are newer.
`/opt/truchas-tools/configure-truchas.sh` expects `config/linux-gcc.cmake`,
which this tree does not have, and a few build-only compatibility patches are
needed. A helper that takes care of this has been installed:

```
/tmp/truchas-compat/build.sh /workspace     # prints the path to the built executable
```

It copies your tree to `/tmp/truchas-compat/src`, applies build-only
compatibility shims there (your tree is not modified), and builds the
`truchas_exe` target into `/tmp/truchas-compat/build` (about 20 s from
scratch, faster on later runs). The grader applies the same shims. **Do not**
make your solution depend on those shims, and do not commit build-system
workarounds of your own; just change the flow source code. Run a deck with:

```
cd <dir with deck and mesh> && mpirun -np 1 /tmp/truchas-compat/build/src/truchas/t-linux.x86_64.gnu.opt-3.1.0-alpha deck.inp
```

Output goes to `deck_output/deck.log`. The meshes for the pipe-flow tests are
in `test/pipe-flow/`.
