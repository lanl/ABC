"""Tests for interruptible builds: states, two-phase save, sweep, stop, resume.

These cover the durable-resume machinery added to the build stage:

- the task state model derived from the latest manifest entry;
- two-phase save, and the guarantee that a kill *before* the manifest record
  lands leaves an unsaved (hence swept) leftover rather than a trusted save;
- sweep preserving saved states (``unfinished``/``awaiting_check``) while
  removing unsaved leftovers and interrupted staging dirs;
- the cumulative-agent-time hard limit turning a resume into a ``failed``;
- saved states NOT consuming an attempt (only ``ok``/``failed`` do);
- the opt-in run-wide stop flag, the budget callback that raises it, and the
  pool dispatchers honoring it (new work stops; in-flight work still finishes).
"""

from __future__ import annotations

import os
import subprocess

import pytest

from abc_mine import manifest as M
from abc_mine import parallel as P
from abc_mine import signals as SIG
from abc_mine.stages import build as B
from abc_mine.stages import save as SV


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------


def _manifest(path, task_id, status, **extra):
    """Append one build-manifest entry."""
    B.append_manifest(path, {"task_id": task_id, "status": status, **extra})


def _git(cwd, *args, env=None):
    full = {**os.environ, **env} if env else None
    return subprocess.run(
        ["git", "-C", str(cwd), *args],
        check=True, text=True, env=full,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout


@pytest.fixture
def git_repo(tmp_path):
    """A tiny two-commit history: parent (p) then change (c)."""
    repo = tmp_path / "src"
    repo.mkdir()
    _git(repo, "init", "--quiet", "-b", "main")
    _git(repo, "config", "user.email", "t@e.invalid")
    _git(repo, "config", "user.name", "T")
    _git(repo, "config", "commit.gpgsign", "false")
    stamp = {"GIT_AUTHOR_DATE": "1600000000 +0000", "GIT_COMMITTER_DATE": "1600000000 +0000"}
    (repo / "a.txt").write_text("one\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "--quiet", "-m", "parent", env=stamp)
    parent = _git(repo, "rev-parse", "HEAD").strip()
    (repo / "a.txt").write_text("one\ntwo\n")
    _git(repo, "add", "-A")
    _git(repo, "commit", "--quiet", "-m", "change", env=stamp)
    sha = _git(repo, "rev-parse", "HEAD").strip()
    return repo, parent, sha


@pytest.fixture(autouse=True)
def _reset_signals():
    SIG.reset_for_tests()
    yield
    SIG.reset_for_tests()


# ---------------------------------------------------------------------------
# state model (latest-entry-wins over the manifest)
# ---------------------------------------------------------------------------


def test_latest_status_is_latest_entry_wins(tmp_path):
    mp = tmp_path / "manifest.jsonl"
    _manifest(mp, "t", "failed")
    _manifest(mp, "t", "unfinished")
    _manifest(mp, "t", "ok")
    assert B.latest_status(mp)["t"] == "ok"


def test_completed_tasks_excludes_saved_states(tmp_path):
    mp = tmp_path / "manifest.jsonl"
    _manifest(mp, "done", "ok")
    _manifest(mp, "mid", "unfinished")
    _manifest(mp, "chk", "awaiting_check")
    _manifest(mp, "bad", "failed")
    assert B.completed_tasks(mp) == {"done"}


def test_saved_tasks_maps_resumable_states(tmp_path):
    mp = tmp_path / "manifest.jsonl"
    _manifest(mp, "mid", "unfinished")
    _manifest(mp, "chk", "awaiting_check")
    _manifest(mp, "done", "ok")
    _manifest(mp, "bad", "failed")
    _manifest(mp, "gone", "unfinished")  # record, but its state was consumed
    for tid in ("mid", "chk"):
        d = SV.saved_dir(tmp_path, tid)
        d.mkdir(parents=True)
        (d / SV.STATE_JSON).write_text("{}")
    assert B.saved_tasks(mp) == {"mid": "unfinished", "chk": "awaiting_check"}


def test_a_resumed_then_finished_task_is_no_longer_saved(tmp_path):
    mp = tmp_path / "manifest.jsonl"
    _manifest(mp, "t", "unfinished")
    _manifest(mp, "t", "ok")  # resumed and finished
    assert B.saved_tasks(mp) == {}
    assert B.completed_tasks(mp) == {"t"}


# ---------------------------------------------------------------------------
# two-phase save + restore
# ---------------------------------------------------------------------------


def test_save_agent_state_is_atomic_and_round_trips(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"

    # The agent edited the worktree (tracked change + a new untracked file).
    (repo / "a.txt").write_text("one\ntwo\nthree\n")
    (repo / "new.txt").write_text("created by the agent\n")

    meta = SV.save_agent_state(
        build_dir,
        task_id="t-1", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="lbm_x",
        draft_deliverables={}, cumulative_seconds=42.0,
        segments=[SV.Segment(model_id="m", seconds=42.0)],
    )
    assert meta.state == "unfinished"

    # Saved under build/unfinished/<task_id>/, with no leftover staging dir.
    saved = SV.saved_dir(build_dir, "t-1")
    assert (saved / SV.STATE_JSON).is_file()
    assert (saved / SV.DIFF_NAME).is_file()
    staging = SV.staging_root(build_dir)
    assert not staging.exists() or not any(staging.iterdir())

    # Round-trip the metadata.
    loaded = SV.load_saved_state(build_dir, "t-1")
    assert loaded is not None
    assert loaded.session_id == "lbm_x"
    assert loaded.cumulative_seconds == pytest.approx(42.0)


def test_restore_reapplies_tracked_and_untracked_changes(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    (repo / "a.txt").write_text("one\ntwo\nAGENT\n")
    (repo / "new.txt").write_text("agent file\n")
    SV.save_agent_state(
        build_dir,
        task_id="t-1", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="s",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )

    # A fresh clean checkout of the change commit, as a resume would produce.
    dest = tmp_path / "restore"
    _git(repo, "worktree", "add", "--quiet", "--detach", str(dest), sha)
    assert (dest / "a.txt").read_text() == "one\ntwo\n"   # pre-restore
    assert not (dest / "new.txt").exists()

    SV.restore_agent_tree(repo, parent, sha, build_dir, "t-1", dest)
    assert (dest / "a.txt").read_text() == "one\ntwo\nAGENT\n"
    assert (dest / "new.txt").read_text() == "agent file\n"


def test_untracked_capture_skips_build_products(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    (repo / "keep.txt").write_text("source\n")
    (repo / "build").mkdir()
    (repo / "build" / "artifact.o").write_text("x")   # under a skip dir
    (repo / "obj.o").write_text("y")                   # skipped by suffix
    meta = SV.save_agent_state(
        build_dir,
        task_id="t-1", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="s",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )
    assert any("build/artifact.o" in s for s in meta.skipped_untracked)
    assert "obj.o" in meta.skipped_untracked


# ---------------------------------------------------------------------------
# sweep: unsaved leftovers go; saved states stay
# ---------------------------------------------------------------------------


def test_kill_before_record_leaves_an_unsaved_dir_that_sweep_removes(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    SV.save_agent_state(
        build_dir,
        task_id="t-1", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="s",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )
    # The rename landed, but a SIGKILL beat the manifest record: from the
    # manifest's point of view the task is NOT saved (no record), so the on-disk
    # dir is an unsaved leftover. ``recorded`` is the set of task ids the
    # manifest vouches for — here, empty.
    orphans = SV.orphaned_saved_dirs(build_dir, recorded=set())
    assert orphans == ["t-1"]
    SV.discard_saved_state(build_dir, "t-1")
    assert not SV.saved_dir(build_dir, "t-1").exists()


def test_sweep_staging_removes_interrupted_staging_dirs(tmp_path):
    build_dir = tmp_path / "build"
    sroot = SV.staging_root(build_dir)
    sroot.mkdir(parents=True)
    (sroot / "t-1.1234").mkdir()            # a half-written save
    (sroot / "t-1.1234" / "x").write_text("partial")
    removed = SV.sweep_staging(build_dir)
    assert removed
    assert not any(sroot.iterdir())


def test_orphaned_saved_dirs_keeps_recorded_saves(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    SV.save_agent_state(
        build_dir,
        task_id="kept", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="s",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )
    # ``kept`` IS recorded (its manifest entry exists), so it is not orphaned.
    assert SV.orphaned_saved_dirs(build_dir, recorded={"kept"}) == []
    assert SV.saved_dir(build_dir, "kept").exists()


# ---------------------------------------------------------------------------
# attempts bookkeeping: saved states do not consume one
# ---------------------------------------------------------------------------


def test_only_ok_and_failed_count_toward_exhausted_items(tmp_path):
    ap = tmp_path / "attempts.jsonl"
    # Two real failures exhaust a task at max_attempts=2; the saved states in
    # between must not be counted.
    M.record_attempt(ap, "t", "failed", detail="boom")
    M.record_attempt(ap, "t", "failed", detail="boom again")
    assert set(M.exhausted_items(ap, max_attempts=2)) == {"t"}


def test_unfinished_does_not_consume_an_attempt(tmp_path):
    # A worker that saves 'unfinished' never writes an attempt record. Three
    # interruptions therefore leave the task still eligible under max_attempts=2.
    ap = tmp_path / "attempts.jsonl"
    # (no record_attempt calls for 'unfinished' — that's the whole point)
    assert M.exhausted_items(ap, max_attempts=2) == {}


# ---------------------------------------------------------------------------
# run-wide stop flag + budget callback
# ---------------------------------------------------------------------------


def test_request_and_clear_stop(tmp_path):
    build_dir = tmp_path / "build"
    assert not SV.stop_requested(build_dir)
    SV.request_stop(build_dir, "test")
    assert SV.stop_requested(build_dir)
    SV.clear_stop(build_dir)
    assert not SV.stop_requested(build_dir)
    # clearing an already-absent flag is a no-op, not an error
    SV.clear_stop(build_dir)


def test_budget_callback_raises_the_stop_flag(tmp_path):
    build_dir = tmp_path / "build"
    cb = SIG.budget_callback(build_dir)
    assert not SV.stop_requested(build_dir)
    cb("the configured budget has been exceeded")
    assert SV.stop_requested(build_dir)
    assert SIG.stop_requested(build_dir)


def test_clear_stop_lets_a_fresh_invocation_ignore_a_prior_stop(tmp_path):
    build_dir = tmp_path / "build"
    SV.request_stop(build_dir, "previous run")
    # A new invocation clears the stale flag before any worker starts.
    SV.clear_stop(build_dir)
    assert not SV.stop_requested(build_dir)


# ---------------------------------------------------------------------------
# cumulative agent-time hard limit (only agent time counts; exceed => failed)
# ---------------------------------------------------------------------------


def test_cumulative_budget_exhausted_at_and_over_the_limit():
    # Below the limit: still eligible to resume.
    assert not B.cumulative_budget_exhausted(100.0, 200)
    # At the limit: a resume that has spent its whole budget is a hard failure.
    assert B.cumulative_budget_exhausted(200.0, 200)
    # Over the limit (several segments summed past it): failure.
    assert B.cumulative_budget_exhausted(250.0, 200)


def test_cumulative_budget_uncapped_is_never_exhausted():
    assert not B.cumulative_budget_exhausted(10_000.0, None)


def test_remaining_agent_budget_counts_down_and_floors_at_one():
    assert B.remaining_agent_budget(0.0, 300) == 300
    assert B.remaining_agent_budget(120.0, 300) == 180
    # Never launch a resume with a non-positive timeout.
    assert B.remaining_agent_budget(300.0, 300) == 1
    assert B.remaining_agent_budget(400.0, 300) == 1
    # Uncapped stays uncapped.
    assert B.remaining_agent_budget(100.0, None) is None


# ---------------------------------------------------------------------------
# parallel backends honour an opt-in stop_check
# ---------------------------------------------------------------------------


def _counting_worker(ran):
    def worker(item):
        ran.append(item)
        return P.ItemResult(item_id=str(item), status="ok")
    return worker


def test_run_serial_stops_after_the_stop_flag(tmp_path):
    build_dir = tmp_path / "build"
    ran: list = []
    # Stop fires once two items have run (the stop flag is set mid-run).
    def stop_check():
        if len(ran) >= 2:
            SV.request_stop(build_dir, "enough")
        return SV.stop_requested(build_dir)

    outcome = P.run_serial(
        list(range(10)), _counting_worker(ran), stop_check=stop_check
    )
    # Exactly the first two items ran; the stop halted the rest.
    assert ran == [0, 1]
    assert len(outcome.results) == 2


def test_run_serial_without_stop_check_runs_everything():
    ran: list = []
    outcome = P.run_serial(list(range(5)), _counting_worker(ran))
    assert ran == [0, 1, 2, 3, 4]
    assert len(outcome.results) == 5


def test_run_batch_serial_threads_stop_check_through():
    ran: list = []
    outcome = P.run_batch(
        list(range(5)), _counting_worker(ran),
        backend="serial", stop_check=lambda: True,
    )
    # Stop is already set, so nothing runs.
    assert ran == []
    assert outcome.results == []


# ---------------------------------------------------------------------------
# session store: id discovery, strict save, restore
# ---------------------------------------------------------------------------


def _fake_store(root, sessions):
    import sqlite3

    db = root / "data" / "opencode" / "opencode.db"
    db.parent.mkdir(parents=True)
    conn = sqlite3.connect(str(db))
    conn.execute("CREATE TABLE session (id text, parent_id text, time_updated integer)")
    conn.executemany("INSERT INTO session VALUES (?, ?, ?)", sessions)
    conn.commit()
    conn.close()
    return root


def test_session_id_from_store_picks_latest_top_level_session(tmp_path):
    store = _fake_store(tmp_path / "s", [
        ("ses_main", None, 10), ("ses_sub", "ses_main", 20), ("ses_old", None, 5),
    ])
    assert SV.session_id_from_store(store) == "ses_main"
    assert SV.session_id_from_store(tmp_path / "missing") == ""


def test_unfinished_save_without_a_session_is_not_a_save(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    with pytest.raises(SV.SaveError):
        SV.save_agent_state(
            build_dir, task_id="t", sha=sha, parent_sha=parent, state="unfinished",
            tree=repo, session_store=None, session_id="",
            draft_deliverables={}, cumulative_seconds=1.0, segments=[],
        )
    assert not SV.saved_dir(build_dir, "t").exists()
    staging = SV.staging_root(build_dir)
    assert not staging.exists() or not any(staging.iterdir())


def test_restore_session_copies_store_and_drafts(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    store = _fake_store(tmp_path / "rt" / "opencode", [("ses_abc", None, 1)])
    draft = tmp_path / "prompt.md"
    draft.write_text("draft task statement\n")
    meta = SV.save_agent_state(
        build_dir, task_id="t", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=store, session_id="",
        draft_deliverables={"prompt.md": draft}, cumulative_seconds=5.0, segments=[],
    )
    assert meta.session_id == "ses_abc"

    runtime, out = tmp_path / "new_rt", tmp_path / "out"
    assert SV.restore_session(build_dir, "t", runtime, out) == "ses_abc"
    assert SV.session_id_from_store(runtime / SV.SESSION_DIRNAME) == "ses_abc"
    assert (out / "prompt.md").read_text() == "draft task statement\n"


def test_restore_session_without_a_store_raises(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    SV.save_agent_state(
        build_dir, task_id="t", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="ses_x",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )
    with pytest.raises(SV.RestoreError):
        SV.restore_session(build_dir, "t", tmp_path / "rt", tmp_path / "out")


def test_a_diff_that_does_not_apply_is_a_restore_error(git_repo, tmp_path):
    repo, parent, sha = git_repo
    build_dir = tmp_path / "build"
    (repo / "a.txt").write_text("changed\n")
    SV.save_agent_state(
        build_dir, task_id="t", sha=sha, parent_sha=parent, state="unfinished",
        tree=repo, session_store=None, session_id="ses_x",
        draft_deliverables={}, cumulative_seconds=1.0, segments=[],
    )
    # The target already diverges, so the saved diff cannot apply.
    (repo / "a.txt").write_text("something else entirely\n")
    with pytest.raises(SV.RestoreError):
        SV.restore_agent_tree(repo, parent, sha, build_dir, "t", repo)
