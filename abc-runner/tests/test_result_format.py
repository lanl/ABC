from __future__ import annotations

import json
import os
import shutil
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from abc_runner import result_format as rf


def _make_base(root: Path) -> Path:
    base = root / "task" / "workspace"
    (base / "src" / "pkg").mkdir(parents=True)
    (base / "src" / "main.F90").write_text("program main\nend program\n")
    (base / "src" / "pkg" / "util.F90").write_text("module util\nend module\n")
    (base / "doc").mkdir()
    (base / "doc" / "old.md").write_text("old docs\n")
    (base / "becomes_file").mkdir()
    (base / "becomes_file" / "child.txt").write_text("child\n")
    (base / "data.bin").write_bytes(b"\0\1\2" * 100)
    (base / "run.sh").write_text("#!/bin/sh\necho hi\n")
    (base / "link_to_main").symlink_to("src/main.F90")
    (base / "__pycache__").mkdir()
    (base / "__pycache__" / "x.pyc").write_bytes(b"cache")
    git = base / ".git" / "objects"
    git.mkdir(parents=True)
    (git / "pack").write_bytes(b"packdata")
    return base


def _run_from(base: Path, root: Path) -> Path:
    """Copy the base into a run dir the way the runner does, then edit it."""
    run = root / "run"
    run.mkdir()
    ws = run / "workspace"
    shutil.copytree(base, ws, ignore=shutil.ignore_patterns(*rf.BASE_IGNORE_PATTERNS))
    (run / "metadata.json").write_text(
        json.dumps({"task_group": "grp", "task": "t1", "files": {"workspace": "workspace/"}})
    )
    (ws / "src" / "main.F90").write_text("program main\n  print *, 'hi'\nend program\n")
    (ws / "src" / "new_mod.F90").write_text("module new_mod\nend module\n")
    (ws / "src" / "newdir" / "deep").mkdir(parents=True)
    (ws / "src" / "newdir" / "deep" / "f.txt").write_text("deep\n")
    (ws / "emptydir").mkdir()
    shutil.rmtree(ws / "doc")
    shutil.rmtree(ws / "becomes_file")
    (ws / "becomes_file").write_text("now a file\n")
    (ws / "data.bin").write_bytes(b"\3\4" * 50)
    (ws / "run.sh").chmod(0o755)
    (ws / "agent_link").symlink_to("/etc/hostname")
    (ws / ".git" / "objects" / "new_loose").write_bytes(b"obj")
    return run


def test_base_scan_matches_runner_copy(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    copy = tmp_path / "copy"
    shutil.copytree(base, copy, ignore=shutil.ignore_patterns(*rf.BASE_IGNORE_PATTERNS))
    assert rf.scan_tree(base, as_base=True).digest == rf.scan_tree(copy).digest


def test_compress_and_restore_round_trip(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    expected = rf.scan_tree(run / "workspace").digest

    manifest = rf.compress_workspace(run, base, task_ref="grp/t1")

    assert not (run / "workspace").exists()
    assert rf.result_format(run) == rf.RESULT_FORMAT_COMPRESSED
    assert manifest["task_ref"] == "grp/t1"
    assert manifest["result"]["tree_digest"] == expected
    assert manifest["base"]["tree_digest"] == rf.scan_tree(base, as_base=True).digest
    assert "doc/old.md" in manifest["deleted"]
    assert "becomes_file/child.txt" in manifest["deleted"]
    assert "becomes_file" in manifest["modified"]
    assert "run.sh" in manifest["modified"]
    assert "src/pkg/util.F90" not in manifest["modified"] + manifest["added"]

    diff = (run / rf.DIFF_NAME).read_text()
    assert "+  print *, 'hi'" in diff
    assert "a/data.bin" in diff and "binary" in diff
    assert ".git/" not in diff

    dest = tmp_path / "restored"
    rf.restore_workspace(run, base, dest)
    assert rf.scan_tree(dest).digest == expected
    assert os.readlink(dest / "agent_link") == "/etc/hostname"
    assert (dest / "link_to_main").is_file() and not (dest / "link_to_main").is_symlink()
    assert (dest / "emptydir").is_dir()
    assert os.access(dest / "run.sh", os.X_OK)


def test_unchanged_workspace_gives_empty_delta(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = tmp_path / "run"
    run.mkdir()
    shutil.copytree(base, run / "workspace", ignore=shutil.ignore_patterns(*rf.BASE_IGNORE_PATTERNS))

    manifest = rf.compress_workspace(run, base, task_ref="grp/t1")

    assert manifest["added"] == manifest["modified"] == manifest["deleted"] == []
    assert (run / rf.DIFF_NAME).read_text() == ""


def test_restore_refuses_different_task_version(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    rf.compress_workspace(run, base, task_ref="grp/t1")
    (base / "src" / "pkg" / "util.F90").write_text("changed upstream\n")

    with pytest.raises(rf.BaseMismatchError, match="grp/t1"):
        rf.restore_workspace(run, base, tmp_path / "restored")
    assert not (tmp_path / "restored").exists()


def test_failed_compression_keeps_workspace(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)

    with pytest.raises(rf.WorkspaceDeltaError):
        rf.compress_workspace(run, tmp_path / "missing", task_ref="grp/t1")

    assert (run / "workspace" / "src" / "main.F90").is_file()
    assert not (run / rf.ARCHIVE_NAME).exists()
    assert not (run / rf.MANIFEST_NAME).exists()


def test_read_only_directories_are_removed(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    locked = run / "workspace" / "locked"
    locked.mkdir()
    (locked / "f").write_text("x")
    locked.chmod(0o555)

    rf.compress_workspace(run, base, task_ref="grp/t1")

    assert not (run / "workspace").exists()


def test_metadata_update_and_expanded_run_discovery(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    assert list(rf.find_expanded_runs([tmp_path])) == [run]

    manifest = rf.compress_workspace(run, base, task_ref="grp/t1", converted_from=rf.RESULT_FORMAT_EXPANDED)
    rf.update_metadata(run, manifest)

    metadata = json.loads((run / "metadata.json").read_text())
    assert metadata["result_format"] == rf.RESULT_FORMAT_COMPRESSED
    assert "workspace" not in metadata["files"]
    assert metadata["files"]["workspace_delta"] == rf.ARCHIVE_NAME
    assert metadata["workspace_delta"]["task_ref"] == "grp/t1"
    assert manifest["converted_from_result_format"] == rf.RESULT_FORMAT_EXPANDED
    assert list(rf.find_expanded_runs([tmp_path])) == []


def test_runner_compresses_and_errors_out(tmp_path: Path) -> None:
    from types import SimpleNamespace

    from abc_runner.runner import BenchmarkRunner

    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    runner = BenchmarkRunner.__new__(BenchmarkRunner)
    runner.keep_workspace = False
    task = SimpleNamespace(workspace_dir=base, task_ref="grp/t1")

    fmt, summary = runner._compress_workspace(task, run)
    assert fmt == rf.RESULT_FORMAT_COMPRESSED
    assert summary["base_tree_digest"].startswith("sha256:")
    assert not (run / "workspace").exists()

    shutil.rmtree(run)
    run = _run_from(base, tmp_path)
    bad = SimpleNamespace(workspace_dir=tmp_path / "missing", task_ref="grp/t1")
    with pytest.raises(rf.WorkspaceDeltaError):
        runner._compress_workspace(bad, run)
    assert (run / "workspace").is_dir()

    runner.keep_workspace = True
    fmt, _ = runner._compress_workspace(task, run)
    assert fmt == rf.RESULT_FORMAT_EXPANDED
    assert (run / "workspace").is_dir()


def test_unreadable_file_errors_out_and_keeps_workspace(tmp_path: Path) -> None:
    if os.geteuid() == 0:
        pytest.skip("root can read anything")
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    secret = run / "workspace" / "secret"
    secret.write_text("x")
    secret.chmod(0)

    with pytest.raises(rf.WorkspaceDeltaError):
        rf.compress_workspace(run, base, task_ref="grp/t1")

    assert (run / "workspace" / "src" / "main.F90").is_file()
    assert not (run / rf.MANIFEST_NAME).exists()
    assert not (run / rf.ARCHIVE_NAME).exists()
    secret.chmod(0o644)


def test_hardlinked_files_round_trip(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)
    ws = run / "workspace"
    (ws / "a.txt").write_text("shared\n")
    os.link(ws / "a.txt", ws / "b.txt")
    expected = rf.scan_tree(ws).digest

    rf.compress_workspace(run, base, task_ref="grp/t1")
    dest = rf.restore_workspace(run, base, tmp_path / "restored")

    assert rf.scan_tree(dest).digest == expected
    assert (dest / "b.txt").read_text() == "shared\n"


def test_restore_deletes_inside_read_only_directory(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    (base / "ro").mkdir()
    (base / "ro" / "gone.txt").write_text("x")
    (base / "ro" / "kept.txt").write_text("y")
    run = _run_from(base, tmp_path)
    (run / "workspace" / "ro" / "gone.txt").unlink()
    expected = rf.scan_tree(run / "workspace").digest
    (base / "ro").chmod(0o555)
    try:
        rf.compress_workspace(run, base, task_ref="grp/t1")
        dest = rf.restore_workspace(run, base, tmp_path / "restored")
        assert rf.scan_tree(dest).digest == expected
    finally:
        (base / "ro").chmod(0o755)


def test_remove_workspace_requires_manifest(tmp_path: Path) -> None:
    base = _make_base(tmp_path)
    run = _run_from(base, tmp_path)

    with pytest.raises(rf.WorkspaceDeltaError, match="refusing"):
        rf.remove_workspace(run)
    assert (run / "workspace").is_dir()


def _task_group(tmp_path: Path) -> tuple[Path, Path]:
    groups = tmp_path / "groups"
    task_dir = groups / "grp" / "t1"
    task_dir.mkdir(parents=True)
    (groups / "grp" / "group.yaml").write_text("id: grp\nname: Grp\n")
    (task_dir / "prompt.md").write_text("do it\n")
    (task_dir / "build_env.sh").write_text("exit 0\n")
    (task_dir / "verification").mkdir()
    (task_dir / "verification" / "verify_solution.sh").write_text("echo PASS\n")
    base = task_dir / "workspace"
    shutil.copytree(_make_base(tmp_path / "src"), base, symlinks=True)
    return groups, base


def _cli_args(tmp_path: Path, groups: Path, archive: Path, monkeypatch, **kw):
    from types import SimpleNamespace

    from abc_runner import cli

    config = tmp_path / "config.yaml"
    config.write_text(f"package_root: {Path(__file__).resolve().parent.parent}\n")
    monkeypatch.setattr(cli, "ensure_smoke_test_installed", lambda: None)
    defaults = dict(paths=[str(archive)], group_map=None, dry_run=False, task_dir=groups, config=config, jobs=1)
    defaults.update(kw)
    return SimpleNamespace(**defaults)


def _runs(base: Path, archive: Path, n: int) -> list[Path]:
    runs = []
    for i in range(n):
        parent = archive / f"r{i}"
        parent.mkdir(parents=True)
        runs.append(_run_from(base, parent))
    return runs


def test_compress_results_cli(tmp_path: Path, monkeypatch, capsys) -> None:
    from abc_runner import cli

    groups, base = _task_group(tmp_path)
    archive = tmp_path / "archive"
    (run,) = _runs(base, archive, 1)
    orphan = archive / "orphan"
    shutil.copytree(run, orphan, symlinks=True)
    (orphan / "metadata.json").write_text(json.dumps({"task_group": "grp", "task": "nope"}))
    args = _cli_args(tmp_path, groups, archive, monkeypatch)

    assert cli.cmd_compress_results(args) == 1
    assert "cannot find the task" in capsys.readouterr().err
    assert (run / "workspace").is_dir(), "nothing is compressed when any task is missing"
    shutil.rmtree(orphan)

    assert cli.cmd_compress_results(args) == 0
    assert rf.result_format(run) == rf.RESULT_FORMAT_COMPRESSED
    assert not (run / "workspace").exists()
    metadata = json.loads((run / "metadata.json").read_text())
    assert metadata["result_format"] == rf.RESULT_FORMAT_COMPRESSED

    assert cli.cmd_compress_results(args) == 0
    assert "compressed 0 of 0 run(s)" in capsys.readouterr().out


def test_compress_results_parallel(tmp_path: Path, monkeypatch) -> None:
    from abc_runner import cli

    groups, base = _task_group(tmp_path)
    archive = tmp_path / "archive"
    runs = _runs(base, archive, 6)
    expected = [rf.scan_tree(r / "workspace").digest for r in runs]

    assert cli.cmd_compress_results(_cli_args(tmp_path, groups, archive, monkeypatch, jobs=3)) == 0

    for run, digest in zip(runs, expected):
        assert rf.result_format(run) == rf.RESULT_FORMAT_COMPRESSED
        dest = rf.restore_workspace(run, base, run.parent / "restored")
        assert rf.scan_tree(dest).digest == digest


def test_compress_results_stops_after_failure(tmp_path: Path, monkeypatch, capsys) -> None:
    from abc_runner import cli

    if os.geteuid() == 0:
        pytest.skip("root can read anything")
    groups, base = _task_group(tmp_path)
    archive = tmp_path / "archive"
    runs = _runs(base, archive, 5)
    bad = runs[0] / "workspace" / "secret"
    bad.write_text("x")
    bad.chmod(0)
    try:
        assert cli.cmd_compress_results(_cli_args(tmp_path, groups, archive, monkeypatch, jobs=1)) == 1
    finally:
        bad.chmod(0o644)

    assert "could not compress" in capsys.readouterr().err
    assert rf.result_format(runs[0]) == rf.RESULT_FORMAT_EXPANDED
    assert not (runs[0] / rf.MANIFEST_NAME).exists()
    assert all(rf.result_format(r) == rf.RESULT_FORMAT_EXPANDED for r in runs[1:]), "no runs start after a failure"


def test_interrupted_compression_is_redone(tmp_path: Path, monkeypatch) -> None:
    from abc_runner import cli

    groups, base = _task_group(tmp_path)
    archive = tmp_path / "archive"
    (run,) = _runs(base, archive, 1)
    expected = rf.scan_tree(run / "workspace").digest
    # Simulate an interruption after metadata was updated but before the
    # workspace was deleted.
    manifest = rf.compress_workspace(run, base, task_ref="grp/t1", remove=False)
    rf.update_metadata(run, manifest)
    assert rf.result_format(run) == rf.RESULT_FORMAT_EXPANDED
    assert list(rf.find_expanded_runs([archive])) == [run]

    assert cli.cmd_compress_results(_cli_args(tmp_path, groups, archive, monkeypatch)) == 0

    assert rf.result_format(run) == rf.RESULT_FORMAT_COMPRESSED
    dest = rf.restore_workspace(run, base, tmp_path / "restored")
    assert rf.scan_tree(dest).digest == expected
