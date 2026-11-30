"""Compressed result format: store a run's workspace as a delta against its task.

The *expanded* result format keeps a full copy of the agent's final
``workspace/`` in every run directory. For large task workspaces (a Truchas
checkout is ~290 MB) that copy is almost entirely the unchanged starting
workspace, repeated for every attempt of every task.

The *compressed* result format replaces ``workspace/`` with three files:

``workspace_delta.json``
    Manifest naming the task (``task_ref``) and recording a tree digest of the
    task's starting workspace (``base.tree_digest``) and of the agent's final
    workspace (``result.tree_digest``), plus the added/modified/deleted paths.
``workspace_delta.tar.gz``
    Every added or modified entry (files, symlinks, directories) exactly as the
    agent left it.
``workspace.diff``
    A human-readable unified diff of text changes outside ``.git/``. For review
    only; restoration uses the tarball.

Restoring the final workspace requires the full benchmark task: the task's
starting workspace is copied, deletions are applied, and the tarball is
extracted on top. Both digests are checked, so restoring against a different
version of the task fails instead of silently producing a different tree.

The base digest describes the workspace *as the runner copies it*:
``shutil.copytree`` with :data:`BASE_IGNORE_PATTERNS`, following symlinks.
"""

from __future__ import annotations

import difflib
import fnmatch
import hashlib
import json
import os
import shutil
import stat
import sys
import tarfile
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable

RESULT_FORMAT_EXPANDED = "expanded"
RESULT_FORMAT_COMPRESSED = "compressed"

DELTA_FORMAT_NAME = "abc-runner-workspace-delta"
WORKSPACE_DIR_NAME = "workspace"
MANIFEST_NAME = "workspace_delta.json"
ARCHIVE_NAME = "workspace_delta.tar.gz"
DIFF_NAME = "workspace.diff"

#: Names the runner skips when copying a task workspace into a run directory.
BASE_IGNORE_PATTERNS = ("__pycache__", "*.pyc")

#: Text files larger than this are listed in workspace.diff but not diffed.
DIFF_MAX_FILE_BYTES = 1024 * 1024

_CHUNK = 1024 * 1024


class WorkspaceDeltaError(RuntimeError):
    """A workspace delta could not be created, verified, or restored."""


class BaseMismatchError(WorkspaceDeltaError):
    """The supplied task workspace is not the one the delta was made against."""


@dataclass(frozen=True)
class Entry:
    """One workspace tree entry: its kind, normalized mode, and content digest."""

    kind: str  # "file" | "symlink" | "dir"
    mode: int  # 0o755 / 0o644 for files, 0 otherwise
    digest: str  # sha256 of file content or symlink target; "" for dirs


@dataclass
class Tree:
    entries: dict[str, Entry]
    total_bytes: int
    skipped: list[str]

    @property
    def digest(self) -> str:
        return tree_digest(self.entries)


# -- hashing --------------------------------------------------------------------


def _file_mode(st_mode: int) -> int:
    return 0o755 if st_mode & 0o111 else 0o644


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as handle:
        while chunk := handle.read(_CHUNK):
            h.update(chunk)
    return h.hexdigest()


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _encode(text: str) -> bytes:
    return text.encode("utf-8", "surrogateescape")


def tree_digest(entries: dict[str, Entry]) -> str:
    """Return a stable digest over every entry's path, kind, mode, and content."""
    h = hashlib.sha256()
    for path in sorted(entries):
        entry = entries[path]
        h.update(_encode(f"{entry.kind}\0{entry.mode:o}\0{entry.digest}\0{path}\n"))
    return f"sha256:{h.hexdigest()}"


def _ignored(name: str) -> bool:
    return any(fnmatch.fnmatch(name, pattern) for pattern in BASE_IGNORE_PATTERNS)


def scan_tree(root: Path, *, as_base: bool = False) -> Tree:
    """Describe every entry under ``root``.

    With ``as_base=True`` the tree is described the way the runner copies a task
    workspace: ignored names are skipped and symlinks are followed. Otherwise
    symlinks are recorded as symlinks (the agent's final workspace).
    """
    root = Path(root)
    if not root.is_dir():
        raise WorkspaceDeltaError(f"not a directory: {root}")
    entries: dict[str, Entry] = {}
    skipped: list[str] = []
    total = 0

    def walk(directory: Path, prefix: str) -> None:
        nonlocal total
        with os.scandir(directory) as it:
            children = sorted(it, key=lambda e: e.name)
        for child in children:
            if as_base and _ignored(child.name):
                continue
            rel = f"{prefix}{child.name}"
            path = Path(child.path)
            if not as_base and child.is_symlink():
                entries[rel] = Entry("symlink", 0, _sha256_bytes(_encode(os.readlink(path))))
                continue
            try:
                st = os.stat(path, follow_symlinks=as_base)
            except OSError as exc:
                raise WorkspaceDeltaError(f"cannot read {path}: {exc}") from exc
            if stat.S_ISDIR(st.st_mode):
                entries[rel] = Entry("dir", 0, "")
                walk(path, f"{rel}/")
            elif stat.S_ISREG(st.st_mode):
                entries[rel] = Entry("file", _file_mode(st.st_mode), _sha256_file(path))
                total += st.st_size
            else:
                skipped.append(rel)

    walk(root, "")
    return Tree(entries, total, skipped)


# -- delta ----------------------------------------------------------------------


@dataclass
class Delta:
    added: list[str]
    modified: list[str]
    deleted: list[str]

    @property
    def members(self) -> list[str]:
        return sorted(self.added + self.modified)


def compute_delta(base: dict[str, Entry], result: dict[str, Entry]) -> Delta:
    added = sorted(p for p in result if p not in base)
    deleted = sorted(p for p in base if p not in result)
    modified = sorted(p for p in result if p in base and base[p] != result[p])
    return Delta(added, modified, deleted)


def _entry_from_member(tar: tarfile.TarFile, member: tarfile.TarInfo) -> Entry:
    if member.isdir():
        return Entry("dir", 0, "")
    if member.issym():
        return Entry("symlink", 0, _sha256_bytes(_encode(member.linkname)))
    if member.isfile():
        handle = tar.extractfile(member)
        if handle is None:
            raise WorkspaceDeltaError(f"cannot read archive member {member.name}")
        h = hashlib.sha256()
        while chunk := handle.read(_CHUNK):
            h.update(chunk)
        return Entry("file", _file_mode(member.mode), h.hexdigest())
    raise WorkspaceDeltaError(f"unexpected archive member type for {member.name}")


def _verify_archive(archive: Path, base: dict[str, Entry], delta: Delta, expected_digest: str) -> None:
    """Check that base minus deletions plus the archive reproduces the result.

    Done in memory from the archive just written, before anything is deleted.
    """
    tree = dict(base)
    for path in delta.deleted:
        tree.pop(path, None)
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar:
            tree[member.name] = _entry_from_member(tar, member)
    actual = tree_digest(tree)
    if actual != expected_digest:
        raise WorkspaceDeltaError(
            f"delta archive does not reproduce the workspace ({actual} != {expected_digest})"
        )


def _write_archive(workspace: Path, members: Iterable[str], archive: Path) -> None:
    tmp = archive.with_name(archive.name + ".partial")
    with tarfile.open(tmp, "w:gz", compresslevel=6) as tar:
        for rel in members:
            # Store every file as a regular member; hardlink members would make
            # restored content depend on member order.
            tar.inodes.clear()
            tar.add(workspace / rel, arcname=rel, recursive=False)
    os.replace(tmp, archive)


# -- human-readable diff --------------------------------------------------------


def _in_git_dir(rel: str) -> bool:
    return rel == ".git" or rel.startswith(".git/")


def _read_text(path: Path) -> tuple[list[str] | None, str | None]:
    """Return (lines, None) for a diffable text file, else (None, reason)."""
    try:
        size = path.stat().st_size
    except OSError as exc:
        return None, f"unreadable ({exc})"
    if size > DIFF_MAX_FILE_BYTES:
        return None, f"{size} bytes, not shown"
    data = path.read_bytes()
    if b"\0" in data:
        return None, "binary"
    try:
        return data.decode("utf-8").splitlines(keepends=True), None
    except UnicodeDecodeError:
        return None, "binary"


def _write_diff(
    base_dir: Path,
    workspace: Path,
    delta: Delta,
    base: dict[str, Entry],
    result: dict[str, Entry],
    out: Path,
) -> None:
    changed = sorted(set(delta.added) | set(delta.modified) | set(delta.deleted))
    with open(out, "w", encoding="utf-8", errors="surrogateescape") as handle:
        for rel in changed:
            if _in_git_dir(rel):
                continue
            old = base.get(rel)
            new = result.get(rel)
            if (old and old.kind == "dir") or (new and new.kind == "dir"):
                continue
            if (old and old.kind != "file") or (new and new.kind != "file"):
                old_desc = old.kind if old else "absent"
                new_desc = new.kind if new else "absent"
                if new and new.kind == "symlink":
                    new_desc = f"symlink -> {os.readlink(workspace / rel)}"
                handle.write(f"diff a/{rel} b/{rel}\n{old_desc} -> {new_desc}\n")
                continue
            old_lines: list[str] = []
            new_lines: list[str] = []
            reason = None
            if old:
                lines, reason = _read_text(base_dir / rel)
                old_lines = lines or []
            if new and reason is None:
                lines, reason = _read_text(workspace / rel)
                new_lines = lines or []
            if reason is not None:
                handle.write(f"diff a/{rel} b/{rel}\nFiles differ ({reason})\n")
                continue
            if old and new and old.mode != new.mode:
                handle.write(f"diff a/{rel} b/{rel}\nmode {old.mode:o} -> {new.mode:o}\n")
            for line in difflib.unified_diff(
                old_lines,
                new_lines,
                fromfile=f"a/{rel}" if old else "/dev/null",
                tofile=f"b/{rel}" if new else "/dev/null",
            ):
                handle.write(line if line.endswith("\n") else line + "\n\\ No newline at end of file\n")


# -- public API -----------------------------------------------------------------


def _rmtree(path: Path) -> None:
    """Remove a tree, making read-only directories writable as needed."""

    def make_writable_and_retry(func, target, *_):
        os.chmod(os.path.dirname(target), stat.S_IRWXU)
        if os.path.isdir(target) and not os.path.islink(target):
            os.chmod(target, stat.S_IRWXU)
        func(target)

    if sys.version_info >= (3, 12):
        shutil.rmtree(path, onexc=make_writable_and_retry)
    else:
        shutil.rmtree(path, onerror=make_writable_and_retry)


def _remove(path: Path) -> None:
    """Remove a file, symlink, or tree if present, even inside a read-only directory."""
    if not (path.is_symlink() or path.exists()):
        return
    if path.is_dir() and not path.is_symlink():
        _rmtree(path)
        return
    try:
        path.unlink()
    except PermissionError:
        path.parent.chmod(stat.S_IRWXU)
        path.unlink()


def read_manifest(run_dir: Path) -> dict[str, Any] | None:
    path = Path(run_dir) / MANIFEST_NAME
    if not path.is_file():
        return None
    with open(path) as handle:
        return json.load(handle)


def result_format(run_dir: Path) -> str | None:
    """Return the result format of a run directory, or None if it has no workspace.

    A run whose ``workspace/`` still exists is expanded even if delta files are
    present: compression only finishes when the workspace is deleted, so such a
    run was interrupted and is compressed again from scratch.
    """
    run_dir = Path(run_dir)
    if (run_dir / WORKSPACE_DIR_NAME).is_dir():
        return RESULT_FORMAT_EXPANDED
    if (run_dir / MANIFEST_NAME).is_file():
        return RESULT_FORMAT_COMPRESSED
    return None


def compress_workspace(
    run_dir: Path,
    base_dir: Path,
    *,
    task_ref: str,
    remove: bool = True,
    converted_from: str | None = None,
) -> dict[str, Any]:
    """Replace ``run_dir/workspace`` with a verified delta against ``base_dir``.

    ``base_dir`` is the task's starting workspace. The delta is written and
    verified before ``workspace/`` is removed. Any failure raises
    :class:`WorkspaceDeltaError`; partial delta files are removed first, and the
    workspace is only deleted once the delta is complete.
    """
    run_dir = Path(run_dir)
    base_dir = Path(base_dir)
    workspace = run_dir / WORKSPACE_DIR_NAME
    if not workspace.is_dir():
        raise WorkspaceDeltaError(f"no workspace to compress in {run_dir}")

    archive = run_dir / ARCHIVE_NAME
    diff = run_dir / DIFF_NAME
    manifest_path = run_dir / MANIFEST_NAME
    try:
        base = scan_tree(base_dir, as_base=True)
        result = scan_tree(workspace)
        delta = compute_delta(base.entries, result.entries)
        _write_archive(workspace, delta.members, archive)
        _verify_archive(archive, base.entries, delta, result.digest)
        _write_diff(base_dir, workspace, delta, base.entries, result.entries, diff)

        manifest: dict[str, Any] = {
            "format": DELTA_FORMAT_NAME,
            "result_format": RESULT_FORMAT_COMPRESSED,
            "task_ref": task_ref,
            "base": {
                "tree_digest": base.digest,
                "entries": len(base.entries),
                "bytes": base.total_bytes,
                "source_path": str(base_dir),
                "ignore_patterns": list(BASE_IGNORE_PATTERNS),
            },
            "result": {
                "tree_digest": result.digest,
                "entries": len(result.entries),
                "bytes": result.total_bytes,
                "skipped_special_files": result.skipped,
            },
            "added": delta.added,
            "modified": delta.modified,
            "deleted": delta.deleted,
            "files": {"archive": ARCHIVE_NAME, "diff": DIFF_NAME},
            "archive_bytes": archive.stat().st_size,
            "created_at": datetime.now(timezone.utc).isoformat(),
            "converted_from_result_format": converted_from,
        }
        tmp_manifest = manifest_path.with_name(manifest_path.name + ".partial")
        with open(tmp_manifest, "w") as handle:
            json.dump(manifest, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.replace(tmp_manifest, manifest_path)
    except BaseException as exc:
        for leftover in (archive, diff, manifest_path, archive.with_name(archive.name + ".partial")):
            leftover.unlink(missing_ok=True)
        if isinstance(exc, WorkspaceDeltaError) or not isinstance(exc, Exception):
            raise
        raise WorkspaceDeltaError(f"could not compress {workspace}: {exc}") from exc

    if remove:
        remove_workspace(run_dir)
    return manifest


def remove_workspace(run_dir: Path) -> None:
    """Delete a run's full workspace once its delta has been written."""
    run_dir = Path(run_dir)
    if not (run_dir / MANIFEST_NAME).is_file():
        raise WorkspaceDeltaError(f"refusing to remove the workspace of {run_dir}: it has no {MANIFEST_NAME}")
    workspace = run_dir / WORKSPACE_DIR_NAME
    try:
        _rmtree(workspace)
    except OSError as exc:
        raise WorkspaceDeltaError(f"delta written but could not remove {workspace}: {exc}") from exc


def compress_expanded_run(run_dir: Path, base_dir: Path, task_ref: str) -> dict[str, Any]:
    """Compress an already-recorded expanded run in place.

    The workspace is deleted only after metadata.json describes the delta, so an
    interruption at any point leaves the run either expanded or fully compressed.
    """
    manifest = compress_workspace(
        run_dir,
        base_dir,
        task_ref=task_ref,
        remove=False,
        converted_from=RESULT_FORMAT_EXPANDED,
    )
    try:
        update_metadata(run_dir, manifest)
    except (OSError, ValueError) as exc:
        raise WorkspaceDeltaError(f"could not update {Path(run_dir) / 'metadata.json'}: {exc}") from exc
    remove_workspace(run_dir)
    return manifest


def summary(manifest: dict[str, Any]) -> dict[str, Any]:
    """Compact form of a manifest for embedding in metadata.json."""
    return {
        "task_ref": manifest["task_ref"],
        "base_tree_digest": manifest["base"]["tree_digest"],
        "result_tree_digest": manifest["result"]["tree_digest"],
        "added": len(manifest["added"]),
        "modified": len(manifest["modified"]),
        "deleted": len(manifest["deleted"]),
        "archive_bytes": manifest["archive_bytes"],
    }


def metadata_files(fmt: str) -> dict[str, str]:
    """The workspace-related ``files`` entries of metadata.json for a format."""
    if fmt == RESULT_FORMAT_COMPRESSED:
        return {
            "workspace_delta": ARCHIVE_NAME,
            "workspace_delta_manifest": MANIFEST_NAME,
            "workspace_diff": DIFF_NAME,
        }
    return {"workspace": f"{WORKSPACE_DIR_NAME}/"}


def update_metadata(run_dir: Path, manifest: dict[str, Any]) -> None:
    """Rewrite a run's metadata.json to describe its compressed workspace."""
    path = Path(run_dir) / "metadata.json"
    with open(path) as handle:
        metadata = json.load(handle)
    metadata["result_format"] = RESULT_FORMAT_COMPRESSED
    files = dict(metadata.get("files") or {})
    files.pop("workspace", None)
    files.update(metadata_files(RESULT_FORMAT_COMPRESSED))
    metadata["files"] = files
    metadata["workspace_delta"] = summary(manifest)
    tmp = path.with_name(path.name + ".partial")
    with open(tmp, "w") as handle:
        json.dump(metadata, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.replace(tmp, path)


def restore_workspace(run_dir: Path, base_dir: Path, dest: Path) -> Path:
    """Rebuild a compressed run's final workspace at ``dest`` from the task's workspace."""
    run_dir = Path(run_dir)
    base_dir = Path(base_dir)
    dest = Path(dest)
    manifest = read_manifest(run_dir)
    if manifest is None:
        raise WorkspaceDeltaError(f"{run_dir} has no {MANIFEST_NAME}; not a compressed run")
    if dest.exists():
        raise WorkspaceDeltaError(f"destination already exists: {dest}")

    base = scan_tree(base_dir, as_base=True)
    if base.digest != manifest["base"]["tree_digest"]:
        raise BaseMismatchError(
            f"task workspace {base_dir} does not match the one this run started from "
            f"(task {manifest['task_ref']}: expected {manifest['base']['tree_digest']}, "
            f"got {base.digest}). Supply the same version of the task."
        )

    shutil.copytree(base_dir, dest, ignore=shutil.ignore_patterns(*BASE_IGNORE_PATTERNS))
    try:
        for rel in sorted(manifest["deleted"], reverse=True):
            _remove(dest / rel)
        with tarfile.open(run_dir / manifest["files"]["archive"], "r:gz") as tar:
            members = tar.getmembers()
            for member in members:
                target = dest / member.name
                if not (target.is_symlink() or target.exists()):
                    continue
                if member.isdir() and target.is_dir() and not target.is_symlink():
                    continue
                _remove(target)
            if sys.version_info >= (3, 12):
                tar.extractall(dest, members=members, filter="tar")
            else:
                tar.extractall(dest, members=members)

        restored = scan_tree(dest)
        if restored.digest != manifest["result"]["tree_digest"]:
            raise WorkspaceDeltaError(
                f"restored workspace digest {restored.digest} does not match "
                f"recorded {manifest['result']['tree_digest']}"
            )
    except BaseException:
        _rmtree(dest)
        raise
    return dest


def find_expanded_runs(paths: Iterable[Path]) -> Iterable[Path]:
    """Yield run directories under ``paths`` that still hold a full workspace."""
    for root in paths:
        root = Path(root)
        if (root / "metadata.json").is_file():
            if result_format(root) == RESULT_FORMAT_EXPANDED:
                yield root
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            if "metadata.json" in filenames:
                dirnames[:] = []
                if result_format(Path(dirpath)) == RESULT_FORMAT_EXPANDED:
                    yield Path(dirpath)
            else:
                dirnames[:] = [d for d in dirnames if d != WORKSPACE_DIR_NAME and not d.startswith(".")]
                dirnames.sort()
