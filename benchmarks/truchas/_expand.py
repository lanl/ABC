#!/usr/bin/env python3
"""Deterministically expand the truchas task group.

Clones the shipped ``truchas.bundle`` into a full (non-shallow) source repo,
then for every task in ``manifest.jsonl`` rebuilds ``workspace/`` as a git
bundle-cutoff checkout at the task's ``parent_sha``: a fresh repository on
branch ``main`` whose ``HEAD`` is ``parent_sha``, with real ancestor history and
nothing after it. This is the same procedure abc-mine's build stage used to
create the original workspaces (``abc_mine.repo.build_cutoff_workspace``,
reproduced in :func:`build_cutoff_workspace` below so expanding needs only git
and Python). Every integrity guarantee is re-asserted (HEAD == cutoff,
``git fsck``, no remote, exact cutoff object set, and absence of the change
commit ``sha``) so no post-cutoff history can leak into a benchmark workspace.

The lightweight per-task material (``prompt.md``, ``build_env.sh``,
``verification/``) is copied verbatim from ``tasks/<task-id>/``.

Usage::

    _expand.py <outdir> [task-id ...]

emits ``<outdir>/truchas/`` as a fully abc-runner-loadable task group. With
task ids, only those tasks are expanded. ``TRUCHAS_EXPAND_JOBS`` (default 4)
sets how many workspaces are built in parallel.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

GROUP_ID = "truchas"

SRC_DIR = Path(os.environ.get("BENCHMARKS_TRUCHAS_SRC_DIR", Path(__file__).resolve().parent))
BUNDLE = SRC_DIR / "truchas.bundle"
MANIFEST = SRC_DIR / "manifest.jsonl"
TASKS_DIR = SRC_DIR / "tasks"

#: Files copied verbatim from the committed per-task source into each expanded
#: task dir. ``workspace/`` is intentionally excluded (it is rebuilt here).
_TASK_SOURCE_ENTRIES = ("prompt.md", "build_env.sh", "verification")


class CutoffError(RuntimeError):
    """Raised when the bundle-cutoff procedure or an integrity check fails."""


@dataclass(frozen=True)
class CutoffResult:
    cutoff_sha: str
    object_count: int


#: Fixed identity/time for the reflog entries git writes while building a
#: workspace, so expanded archives do not record whoever ran the expansion.
_GIT_ENV = {
    **os.environ,
    "GIT_COMMITTER_NAME": "benchmarks-expand",
    "GIT_COMMITTER_EMAIL": "benchmarks-expand@localhost",
    "GIT_COMMITTER_DATE": "1970-01-01T00:00:00Z",
}


def _git(repo: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(repo), *args],
        env=_GIT_ENV,
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise CutoffError(f"git {' '.join(args)} failed in {repo}: {proc.stderr.strip()}")
    return proc.stdout


_ref_lock = threading.Lock()
_ref_counter = 0


def _unique_tmpref() -> str:
    global _ref_counter
    with _ref_lock:
        _ref_counter += 1
        return f"refs/benchmarks-expand/cutoff-{os.getpid()}-{_ref_counter}"


def build_cutoff_workspace(
    repo: Path, cutoff: str, dest: Path, *, forbidden_sha: str | None = None
) -> CutoffResult:
    """Build a fresh repository at ``dest`` whose history stops at ``cutoff``.

    A bundle of precisely the objects reachable from ``cutoff`` is created from
    ``repo`` and fetched into a brand-new ``git init`` repository, checked out on
    branch ``main``. The result has a real ``.git`` directory, genuine ancestor
    history, no descendant objects and no remote; each property is asserted.
    """
    repo, dest = Path(repo), Path(dest)
    if _git(repo, "rev-parse", "--is-shallow-repository").strip() == "true":
        raise CutoffError(f"source repository is shallow: {repo}")
    cutoff_oid = _git(repo, "rev-parse", "--verify", f"{cutoff}^{{commit}}").strip()
    if dest.exists():
        raise CutoffError(f"destination already exists: {dest}")

    tmpref = _unique_tmpref()
    with tempfile.TemporaryDirectory(prefix="truchas-cutoff-") as td:
        bundle = Path(td) / "cutoff.bundle"
        expected_raw = _git(repo, "rev-list", "--objects", cutoff_oid)
        expected = sorted(
            {line.split(" ", 1)[0] for line in expected_raw.splitlines() if line.strip()}
        )
        try:
            _git(repo, "update-ref", tmpref, cutoff_oid)
            _git(repo, "bundle", "create", str(bundle), tmpref)
        finally:
            subprocess.run(
                ["git", "-C", str(repo), "update-ref", "-d", tmpref],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

        dest.parent.mkdir(parents=True, exist_ok=True)
        _git(dest.parent, "init", "--quiet", str(dest))
        _git(dest, "fetch", "--quiet", str(bundle), tmpref)
        try:
            _git(dest, "switch", "--quiet", "--create", "main", "FETCH_HEAD")
        except CutoffError:
            # `git switch` predates some deployed gits; fall back.
            _git(dest, "checkout", "--quiet", "-b", "main", "FETCH_HEAD")

    head = _git(dest, "rev-parse", "HEAD").strip()
    if head != cutoff_oid:
        raise CutoffError(f"HEAD {head} != requested cutoff {cutoff_oid}")

    fsck = subprocess.run(
        ["git", "-C", str(dest), "fsck", "--full", "--no-reflogs"],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
    )
    if fsck.returncode != 0:
        raise CutoffError(f"git fsck failed on the cutoff workspace: {fsck.stderr.strip()}")

    if _git(dest, "remote").strip():
        raise CutoffError(f"cutoff workspace unexpectedly has a remote: {dest}")

    actual_raw = _git(dest, "cat-file", "--batch-all-objects", "--batch-check=%(objectname)")
    actual = sorted({line.strip() for line in actual_raw.splitlines() if line.strip()})
    if actual != expected:
        raise CutoffError(
            "cutoff workspace object database is not the exact expected set "
            f"(expected {len(expected)} objects, found {len(actual)})"
        )

    if forbidden_sha:
        present = subprocess.run(
            ["git", "-C", str(dest), "cat-file", "-e", f"{forbidden_sha}^{{commit}}"],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if present.returncode == 0:
            raise CutoffError(
                f"cutoff workspace contains the forbidden descendant commit "
                f"{forbidden_sha}; the starting state would leak the solution"
            )

    return CutoffResult(cutoff_sha=cutoff_oid, object_count=len(actual))


def _load_manifest() -> list[dict]:
    entries: list[dict] = []
    with open(MANIFEST) as f:
        for line in f:
            line = line.strip()
            if line:
                entries.append(json.loads(line))
    return entries


def _clone_bundle(dest: Path) -> None:
    """Clone the full-history bundle into a non-shallow working repo."""
    subprocess.run(
        ["git", "clone", "--quiet", "--no-checkout", str(BUNDLE), str(dest)],
        check=True,
    )


def _copy_task_source(task_id: str, task_out: Path) -> None:
    src = TASKS_DIR / task_id
    task_out.mkdir(parents=True, exist_ok=True)
    for name in _TASK_SOURCE_ENTRIES:
        s = src / name
        d = task_out / name
        if s.is_dir():
            shutil.copytree(s, d)
        elif s.is_file():
            shutil.copy2(s, d)
        else:
            raise SystemExit(f"missing task source {name!r} for {task_id!r}: {s}")
    # Preserve executable bits on the scripts.
    be = task_out / "build_env.sh"
    if be.is_file():
        be.chmod(0o755)
    vs = task_out / "verification" / "verify_solution.sh"
    if vs.is_file():
        vs.chmod(0o755)


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    out_group = Path(argv[1]) / GROUP_ID
    only = set(argv[2:])

    if not BUNDLE.is_file():
        raise SystemExit(f"truchas.bundle not found: {BUNDLE}")

    entries = _load_manifest()
    if only:
        unknown = only - {e["task_id"] for e in entries}
        if unknown:
            raise SystemExit(f"unknown task id(s): {', '.join(sorted(unknown))}")
        entries = [e for e in entries if e["task_id"] in only]

    if out_group.exists():
        shutil.rmtree(out_group)
    out_group.mkdir(parents=True)

    # Group-level files.
    for name in ("group.yaml", "Dockerfile.jinja2", "group_prompt.md"):
        src = SRC_DIR / name
        if src.is_file():
            shutil.copy2(src, out_group / name)
        elif name != "group_prompt.md":  # group_prompt.md is optional
            raise SystemExit(f"missing required group file: {src}")

    print(f"expanding {len(entries)} truchas task(s)")
    jobs = max(1, int(os.environ.get("TRUCHAS_EXPAND_JOBS", "4")))

    with tempfile.TemporaryDirectory(prefix="truchas-expand-src.") as tmp:
        source_repo = Path(tmp) / "truchas-src"
        _clone_bundle(source_repo)

        def expand_one(entry: dict) -> str:
            task_id = entry["task_id"]
            task_out = out_group / task_id
            _copy_task_source(task_id, task_out)
            # Rebuild workspace/ at the cutoff. build_cutoff_workspace hard-fails
            # unless the result is exactly the cutoff object set with the change
            # commit absent, so future history can never leak in.
            result = build_cutoff_workspace(
                source_repo,
                entry["parent_sha"],
                task_out / "workspace",
                forbidden_sha=entry["sha"],
            )
            return f"  {task_id}: cutoff {result.cutoff_sha[:10]} ({result.object_count} objects)"

        with ThreadPoolExecutor(max_workers=jobs) as pool:
            for line in pool.map(expand_one, entries):
                print(line, flush=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
