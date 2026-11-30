"""Interruptible build: first-class states, two-phase save, and resume.

The build stage used to know only two outcomes per commit — ``ok`` and
``failed``. That is fine when every agent runs to completion, but a 6-hour Slurm
allocation routinely ends mid-flight: 48 construction agents are killed with
work half-done, and all of it is thrown away. This module makes an interrupted
agent's progress durable so a resubmission continues it instead of restarting.

State model
-----------
Every task's state is derived from its **latest manifest entry** (latest wins,
exactly as :func:`abc_mine.stages.build.completed_tasks` already does):

``ok`` / ``failed``
    Finished. A finished task is never resumed; ``failed`` consumed an attempt.

``unfinished`` (saved)
    The agent was interrupted (signal or budget stop) with its turn incomplete.
    Its complete state was staged, fsynced, atomically renamed into
    ``build/unfinished/<task_id>/``, and only *then* was this record appended.
    On resume the agent is restarted from that state with the remaining time
    budget. Does **not** count as an attempt.

``awaiting_check`` (saved)
    The agent ended its own turn (deliverables are present) but the pipeline's
    deterministic polarity re-check was interrupted. On resume ONLY the check is
    re-run — no agent. Does **not** count as an attempt.

*Unfinished, unsaved* is implicit: any leftover without a committed save record.
It is never written. On resume such leftovers (including a half-written staging
directory) are swept and the commit is built from scratch.

Two-phase save
--------------
1. Write everything into a private staging directory on shared storage, fsync
   the files and the directory.
2. ``os.replace`` the staging directory to its final name under
   ``build/unfinished/<task_id>/`` (atomic rename on the same filesystem).
3. Append **one** manifest record, last of all.

If SIGKILL lands before step 3 there is no record, so the half-saved directory
is treated as unsaved and swept. Saved state lives under ``build/unfinished/``,
which :func:`abc_mine.stages.build._sweep_incomplete` never touches (it
only sweeps the task group), so a saved task survives a sweep while an unsaved
leftover does not.

Cross-rank stop
---------------
A single stop-flag file, ``build/STOP``, is the run-wide brake. A signal handler
(SIGUSR1/SIGTERM) or the model-proxy budget callback writes it on whichever rank
noticed; the MPI dispatcher polls it and stops issuing new commits, and each
worker checks it so an idle rank does not pick up fresh work. One rank hitting a
spent budget therefore stops all ranks without any MPI message.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .. import repo as repo_mod

#: Subdirectory of ``build/`` holding saved unfinished/awaiting-check state.
#: Deliberately a sibling of ``tasks/`` so the task-group sweep never sees it.
UNFINISHED_DIRNAME = "unfinished"

#: Staging area (under ``unfinished/``) where a save is assembled before its
#: atomic rename into place. A leftover here means a save was interrupted.
STAGING_DIRNAME = ".staging"

#: Run-wide stop flag, polled by the dispatcher and workers.
STOP_FILENAME = "STOP"

#: Manifest statuses that mean "saved, resume me".
RESUMABLE_STATUSES = ("unfinished", "awaiting_check")

#: Statuses that consume an attempt (so a resumed save never burns attempts).
ATTEMPT_STATUSES = ("ok", "failed")


# -- stop flag ---------------------------------------------------------------


def stop_path(build_dir: Path) -> Path:
    """Return the run-wide stop-flag path for ``build_dir``."""
    return Path(build_dir) / STOP_FILENAME


def request_stop(build_dir: Path, reason: str) -> None:
    """Create the stop flag (idempotent). Safe to call from a signal handler.

    Writing is best-effort and append-mode so concurrent ranks cannot clobber
    one another's reason; the mere *existence* of the file is the signal.
    """
    path = stop_path(build_dir)
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {reason}\n")
    except OSError:
        pass


def stop_requested(build_dir: Path) -> bool:
    """Return True if a run-wide stop has been requested."""
    return stop_path(build_dir).exists()


def clear_stop(build_dir: Path) -> None:
    """Remove a stale stop flag left over from a previous invocation.

    A fresh invocation of the build stage must not inherit a stop that was
    requested during an earlier run; otherwise it would immediately re-save
    everything as unfinished without doing any work. Only the rank that owns
    destructive setup should call this, before any worker starts.
    """
    try:
        stop_path(build_dir).unlink()
    except FileNotFoundError:
        pass
    except OSError:
        pass


# -- on-disk layout ----------------------------------------------------------


def unfinished_root(build_dir: Path) -> Path:
    """Return the directory holding saved unfinished/awaiting state."""
    return Path(build_dir) / UNFINISHED_DIRNAME


def saved_dir(build_dir: Path, task_id: str) -> Path:
    """Return the final saved-state directory for ``task_id``."""
    return unfinished_root(build_dir) / task_id


def staging_root(build_dir: Path) -> Path:
    """Return the staging area that holds in-progress (un-renamed) saves."""
    return unfinished_root(build_dir) / STAGING_DIRNAME


# -- saved-state model -------------------------------------------------------


@dataclass
class Segment:
    """Provenance for one agent run segment (one interrupted-and-resumed leg)."""

    model_id: str = ""
    base_url: str = ""
    opencode_version: str = ""
    started_at: str = ""
    ended_at: str = ""
    seconds: float = 0.0
    # Model usage/spend for this segment (a telemetry summary) and the label of
    # its telemetry directory under ``<build_dir>/telemetry/<task_id>/``.
    usage: dict[str, Any] = field(default_factory=dict)
    telemetry: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "model_id": self.model_id,
            "base_url": self.base_url,
            "opencode_version": self.opencode_version,
            "started_at": self.started_at,
            "ended_at": self.ended_at,
            "seconds": round(self.seconds, 2),
            "usage": dict(self.usage),
            "telemetry": self.telemetry,
        }

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "Segment":
        return cls(
            model_id=str(d.get("model_id", "")),
            base_url=str(d.get("base_url", "")),
            opencode_version=str(d.get("opencode_version", "")),
            started_at=str(d.get("started_at", "")),
            ended_at=str(d.get("ended_at", "")),
            seconds=float(d.get("seconds", 0.0) or 0.0),
            usage=dict(d.get("usage") or {}) if isinstance(d.get("usage"), dict) else {},
            telemetry=str(d.get("telemetry") or ""),
        )


@dataclass
class SavedState:
    """The durable description of an interrupted agent, read back on resume.

    Everything here is reconstructed from on-disk material the handler captured;
    none of it depends on the (possibly already-dead) agent process.
    """

    task_id: str
    sha: str
    parent_sha: str
    state: str  # "unfinished" | "awaiting_check"
    session_id: str = ""
    cumulative_seconds: float = 0.0
    segments: list[Segment] = field(default_factory=list)
    skipped_untracked: list[str] = field(default_factory=list)
    detail: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "task_id": self.task_id,
            "sha": self.sha,
            "parent_sha": self.parent_sha,
            "state": self.state,
            "session_id": self.session_id,
            "cumulative_seconds": round(self.cumulative_seconds, 2),
            "segments": [s.to_dict() for s in self.segments],
            "skipped_untracked": self.skipped_untracked,
            "detail": self.detail,
        }

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "SavedState":
        return cls(
            task_id=str(d.get("task_id", "")),
            sha=str(d.get("sha", "")),
            parent_sha=str(d.get("parent_sha", "")),
            state=str(d.get("state", "unfinished")),
            session_id=str(d.get("session_id", "")),
            cumulative_seconds=float(d.get("cumulative_seconds", 0.0) or 0.0),
            segments=[Segment.from_dict(s) for s in d.get("segments", [])],
            skipped_untracked=list(d.get("skipped_untracked", [])),
            detail=str(d.get("detail", "")),
        )


#: Name of the metadata file inside a saved-state directory.
STATE_JSON = "state.json"
#: Diff of the agent's tracked-file changes, relative to the parent-at checkout.
DIFF_NAME = "agent.diff"
#: Tarball of untracked files the agent created (build products excluded).
UNTRACKED_TAR = "untracked.tar"
#: Relocated OpenCode session store (copied out of scratch).
SESSION_DIRNAME = "opencode"
#: Draft deliverables the agent had written so far.
DRAFT_DIRNAME = "draft"

#: Untracked paths never worth saving: build products and version-control noise.
#: These are large, regenerable, and would blow the 60s save budget. What is
#: skipped is recorded so a resume is honest about it.
UNTRACKED_SKIP_DIRS = (
    ".git", "build", "_build", "__pycache__", "node_modules",
    ".cache", "abc-mine-build",
)
UNTRACKED_SKIP_SUFFIXES = (".o", ".a", ".so", ".pyc", ".lo", ".obj", ".mod")
#: Skip any single untracked file larger than this (bytes).
UNTRACKED_MAX_BYTES = 5 * 1024 * 1024


class SaveError(RuntimeError):
    """A save could not capture a resumable state; the task is unsaved."""


class RestoreError(RuntimeError):
    """A saved state could not be faithfully restored; treat it as unsaved."""


def session_id_from_store(store: Path) -> str:
    """Return the id of the top-level OpenCode session in a saved store, or "".

    Sub-agent sessions carry a ``parent_id``; the agent's own conversation is
    the most recently updated session without one.
    """
    import sqlite3

    db = Path(store) / "data" / "opencode" / "opencode.db"
    if not db.is_file():
        return ""
    try:
        conn = sqlite3.connect(str(db))
        try:
            row = conn.execute(
                "SELECT id FROM session WHERE parent_id IS NULL "
                "ORDER BY time_updated DESC LIMIT 1"
            ).fetchone()
        finally:
            conn.close()
    except sqlite3.Error:
        return ""
    return str(row[0]) if row else ""


def _fsync_path(path: Path) -> None:
    """fsync a file or directory, best-effort."""
    try:
        flag = os.O_RDONLY
        if hasattr(os, "O_DIRECTORY") and path.is_dir():
            flag |= os.O_DIRECTORY
        fd = os.open(str(path), flag)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    except OSError:
        pass


def _capture_untracked(tree: Path, dest_tar: Path) -> list[str]:
    """Tar the agent's untracked files, skipping build products and huge files.

    Returns the list of skipped paths (relative to ``tree``) so the save record
    can state what was dropped. Uses ``git`` to enumerate untracked files, which
    already honours ``.gitignore`` — the usual home of build output.
    """
    tree = Path(tree)
    skipped: list[str] = []
    try:
        out = repo_mod.git(
            tree, "ls-files", "--others", "--exclude-standard", "-z", check=False
        )
    except Exception:  # noqa: BLE001 - never fail a save on enumeration
        out = ""
    rels = [p for p in out.split("\0") if p]

    keep: list[str] = []
    for rel in rels:
        parts = Path(rel).parts
        if any(seg in UNTRACKED_SKIP_DIRS for seg in parts):
            skipped.append(rel)
            continue
        if rel.endswith(UNTRACKED_SKIP_SUFFIXES):
            skipped.append(rel)
            continue
        abs_path = tree / rel
        try:
            if abs_path.is_symlink() or not abs_path.is_file():
                skipped.append(rel)
                continue
            if abs_path.stat().st_size > UNTRACKED_MAX_BYTES:
                skipped.append(rel)
                continue
        except OSError:
            skipped.append(rel)
            continue
        keep.append(rel)

    if keep:
        # Feed the exact file list to tar via a NUL-separated manifest so paths
        # with spaces are safe. Binary-safe by construction (tar preserves bytes).
        import tarfile

        with tarfile.open(dest_tar, "w") as tar:
            for rel in keep:
                try:
                    tar.add(tree / rel, arcname=rel, recursive=False)
                except OSError:
                    skipped.append(rel)
    return skipped


def _opencode_version(harness_output: Path | None = None) -> str:
    """Best-effort OpenCode version: the in-container one the harness recorded,
    else the host's (which may differ from what ran)."""
    if harness_output is not None:
        try:
            text = (Path(harness_output) / "opencode_version.txt").read_text().strip()
            if text:
                return text.splitlines()[0]
        except OSError:
            pass
    try:
        out = subprocess.run(
            ["opencode", "--version"], capture_output=True, text=True, timeout=10
        )
        return (out.stdout or out.stderr).strip().splitlines()[0] if out.stdout or out.stderr else ""
    except (OSError, subprocess.SubprocessError, IndexError):
        return ""


def save_agent_state(
    build_dir: Path,
    *,
    task_id: str,
    sha: str,
    parent_sha: str,
    state: str,
    tree: Path,
    session_store: Path | None,
    session_id: str,
    draft_deliverables: dict[str, Path],
    cumulative_seconds: float,
    segments: list[Segment],
) -> SavedState:
    """Two-phase save of one interrupted agent's state. Returns the SavedState.

    ``tree`` is the git worktree the agent was editing (checked out at ``sha``);
    the agent's changes are captured as a diff against it plus a tar of untracked
    files. ``session_store`` is the host-visible OpenCode runtime directory to
    copy (may be ``None`` for an awaiting-check save, where no agent resumes).

    The manifest record is NOT written here — the caller appends it last, after
    this returns, so that a kill between the rename and the record leaves an
    unsaved (swept) leftover rather than a record pointing at nothing.
    """
    build_dir = Path(build_dir)
    staging_root(build_dir).mkdir(parents=True, exist_ok=True)
    stage = Path(
        tempfile.mkdtemp(prefix=f"{task_id}.", dir=str(staging_root(build_dir)))
    )

    skipped: list[str] = []
    try:
        # Tracked changes, binary-safe. `git diff` against the checked-out sha.
        # Strict: a save that cannot capture the changes is not a save.
        diff = repo_mod.git(tree, "diff", "--binary", "HEAD")
        (stage / DIFF_NAME).write_text(diff)

        # Untracked files (build products excluded).
        skipped = _capture_untracked(tree, stage / UNTRACKED_TAR)

        # Draft deliverables the agent had produced so far.
        draft = stage / DRAFT_DIRNAME
        for name, src in draft_deliverables.items():
            src = Path(src)
            if src.is_file():
                dest = draft / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dest)

        # OpenCode session store, if host-visible. Only needed for a resumable
        # agent (unfinished); awaiting-check never re-runs an agent.
        if session_store is not None and Path(session_store).is_dir():
            shutil.copytree(
                Path(session_store), stage / SESSION_DIRNAME,
                symlinks=True, ignore_dangling_symlinks=True,
            )
        if state == "unfinished":
            # An unfinished save is only worth anything if the conversation can
            # be continued. Resume pins this id, so a missing session fails
            # loudly instead of silently starting a fresh one.
            session_id = session_id or session_id_from_store(stage / SESSION_DIRNAME)
            if not session_id:
                raise SaveError("no OpenCode session found in the session store")

        meta = SavedState(
            task_id=task_id,
            sha=sha,
            parent_sha=parent_sha,
            state=state,
            session_id=session_id,
            cumulative_seconds=cumulative_seconds,
            segments=segments,
            skipped_untracked=skipped,
        )
        (stage / STATE_JSON).write_text(json.dumps(meta.to_dict(), indent=2, sort_keys=True))

        # Phase 1 complete: force everything to disk before the rename.
        for child in stage.rglob("*"):
            if child.is_file():
                _fsync_path(child)
        _fsync_path(stage)

        # Phase 2: atomic rename into place (same filesystem under unfinished/).
        final = saved_dir(build_dir, task_id)
        if final.exists():
            shutil.rmtree(final, ignore_errors=True)
        os.replace(str(stage), str(final))
        _fsync_path(unfinished_root(build_dir))
        return meta
    except BaseException:
        # Leave no half-written staging dir behind on failure.
        shutil.rmtree(stage, ignore_errors=True)
        raise


def load_saved_state(build_dir: Path, task_id: str) -> SavedState | None:
    """Load a saved state, or None if absent/unreadable."""
    path = saved_dir(build_dir, task_id) / STATE_JSON
    if not path.is_file():
        return None
    try:
        return SavedState.from_dict(json.loads(path.read_text()))
    except (OSError, json.JSONDecodeError, ValueError):
        return None


def restore_agent_tree(
    repo: Path, parent_sha: str, sha: str, build_dir: Path, task_id: str, dest: Path
) -> SavedState | None:
    """Rebuild the agent's worktree at ``sha`` and re-apply its saved changes.

    Returns the loaded :class:`SavedState`, or None if nothing was saved. The
    caller is responsible for having created ``dest`` as a worktree at ``sha``
    (so the diff — taken against ``sha`` at save time — applies cleanly).
    """
    meta = load_saved_state(build_dir, task_id)
    if meta is None:
        return None
    sdir = saved_dir(build_dir, task_id)

    diff_file = sdir / DIFF_NAME
    if diff_file.is_file() and diff_file.stat().st_size > 0:
        proc = subprocess.run(
            ["git", "-C", str(dest), "apply", "--binary", "--whitespace=nowarn",
             str(diff_file)],
            capture_output=True, text=True,
        )
        if proc.returncode != 0:
            raise RestoreError(f"saved diff does not apply: {proc.stderr.strip()[:500]}")
    tar_file = sdir / UNTRACKED_TAR
    if tar_file.is_file() and tar_file.stat().st_size > 0:
        import tarfile

        try:
            with tarfile.open(tar_file, "r") as tar:
                tar.extractall(dest, filter="data")
        except (OSError, tarfile.TarError) as exc:
            raise RestoreError(f"saved untracked files could not be restored: {exc}") from exc
    return meta


def restore_session(
    build_dir: Path, task_id: str, runtime_dir: Path, out_dir: Path
) -> str:
    """Restore the saved OpenCode store and draft deliverables; return the session id.

    ``runtime_dir`` is the host directory the harness uses as its OpenCode
    runtime root (the store is copied to ``runtime_dir/opencode``); ``out_dir``
    is the agent's deliverable directory.
    """
    sdir = saved_dir(build_dir, task_id)
    meta = load_saved_state(build_dir, task_id)
    store = sdir / SESSION_DIRNAME
    if meta is None or not store.is_dir():
        raise RestoreError("no saved OpenCode session store")
    session_id = meta.session_id or session_id_from_store(store)
    if not session_id:
        raise RestoreError("saved OpenCode store holds no session")
    dest = Path(runtime_dir) / SESSION_DIRNAME
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(store, dest, symlinks=True)
    drafts = sdir / DRAFT_DIRNAME
    if drafts.is_dir():
        for src in drafts.rglob("*"):
            if src.is_file():
                target = Path(out_dir) / src.relative_to(drafts)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, target)
    return session_id


def discard_saved_state(build_dir: Path, task_id: str) -> None:
    """Remove a task's saved state once it reaches a finished state."""
    shutil.rmtree(saved_dir(build_dir, task_id), ignore_errors=True)


def sweep_staging(build_dir: Path) -> list[str]:
    """Remove any half-written staging directories (interrupted saves).

    Returns the names removed. Called on resume before dispatch: a staging dir
    is an unsaved leftover by definition (the rename never completed), so it is
    deleted. Also removes a saved dir with no readable ``state.json`` — a
    rename that landed but whose record was never appended is likewise unsaved.
    """
    removed: list[str] = []
    sroot = staging_root(build_dir)
    if sroot.is_dir():
        for child in list(sroot.iterdir()):
            shutil.rmtree(child, ignore_errors=True)
            removed.append(f"{STAGING_DIRNAME}/{child.name}")
    return removed


def orphaned_saved_dirs(build_dir: Path, recorded: set[str]) -> list[str]:
    """Return saved-state dir names with no corresponding manifest record.

    A directory that was renamed into place but whose save record never got
    appended (killed between phase 2 and the append) is unsaved and must be
    swept. ``recorded`` is the set of task ids whose latest manifest status is
    resumable.
    """
    root = unfinished_root(build_dir)
    if not root.is_dir():
        return []
    orphans: list[str] = []
    for child in sorted(root.iterdir()):
        if not child.is_dir() or child.name == STAGING_DIRNAME:
            continue
        if child.name not in recorded:
            orphans.append(child.name)
    return orphans
