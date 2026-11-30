"""Run-wide stop signalling for the build stage.

Slurm delivers an early warning (SIGUSR1, via ``#SBATCH --signal=USR1@600``)
some minutes before the hard wall, then SIGTERM at the wall. Either one — plus a
model-proxy budget-exhaustion callback — must trigger the *same* response:
request a run-wide stop so the dispatcher stops handing out commits and every
in-flight agent is saved rather than discarded.

The handler itself does almost nothing: it writes the stop flag (see
:mod:`abc_mine.stages.save`) and sets a process-local event. Doing real
work in a signal handler is unsafe, and in any case srun often delivers the
signal to the agent's child processes (ch-run/opencode) directly, so by the time
the handler runs the agent may already be dead. The save therefore happens
cooperatively in the worker loop, driven off on-disk state, not from the handler.
"""

from __future__ import annotations

import signal
import threading
from pathlib import Path

from .stages import save as save_mod

#: Process-local event, set by the handler. Workers poll it between phases.
_STOP_EVENT = threading.Event()
#: The build dir the handler writes the stop flag into. Set at install time.
_BUILD_DIR: Path | None = None
#: Signals we trap. SIGUSR1 is the early warning; SIGTERM the last chance.
_TRAPPED = (signal.SIGUSR1, signal.SIGTERM)
_PREVIOUS: dict[int, object] = {}


def install(build_dir: Path) -> None:
    """Install stop handlers for SIGUSR1/SIGTERM. Idempotent.

    Only installs on the main thread (Python only allows handler registration
    there); under MPI the per-rank process installs in its own main thread,
    which is where srun delivers the signal.
    """
    global _BUILD_DIR
    _BUILD_DIR = Path(build_dir)
    if threading.current_thread() is not threading.main_thread():
        return
    for sig in _TRAPPED:
        try:
            _PREVIOUS[sig] = signal.getsignal(sig)
            signal.signal(sig, _handle)
        except (ValueError, OSError):
            pass


def _handle(signum: int, _frame) -> None:  # pragma: no cover - exercised via subprocess
    """Signal handler: request a run-wide stop. Async-signal-safe-ish."""
    name = signal.Signals(signum).name
    if _BUILD_DIR is not None:
        save_mod.request_stop(_BUILD_DIR, f"signal {name}")
    _STOP_EVENT.set()


def budget_callback(build_dir: Path):
    """Return a callback for the model proxy that requests a run-wide stop.

    Budget exhaustion is detected inside the (host-side) proxy broker thread, so
    the callback runs there; it must only touch the stop flag and the event,
    both of which are thread-safe.
    """
    build_dir = Path(build_dir)

    def _cb(detail: str) -> None:
        save_mod.request_stop(build_dir, f"budget exhausted: {detail[:200]}")
        _STOP_EVENT.set()

    return _cb


def stop_requested(build_dir: Path | None = None) -> bool:
    """True if a stop was requested in-process or via the shared flag."""
    if _STOP_EVENT.is_set():
        return True
    bd = build_dir if build_dir is not None else _BUILD_DIR
    return bd is not None and save_mod.stop_requested(bd)


def reset_for_tests() -> None:
    """Clear process-local state (test helper only)."""
    _STOP_EVENT.clear()
    global _BUILD_DIR
    _BUILD_DIR = None
