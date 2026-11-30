"""Tests for usage, spend, and wall-time telemetry.

No model is called and no container runs: proxy ``usage.jsonl`` files and
OpenCode session stores are written by hand, and the agent runner is faked.
"""

from __future__ import annotations

import json
import sqlite3
import subprocess
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml

from abc_mine import cli
from abc_mine import config as C
from abc_mine import manifest as M
from abc_mine import prompts as prompts_mod
from abc_mine import repo as repo_mod
from abc_mine import sandbox as S
from abc_mine import telemetry as T
from abc_mine.stages import build as B
from abc_mine.stages import save as SV
from abc_mine.stages import screen as SCR

PRICING = {
    "currency": "USD",
    "input_per_1m": 3.0,
    "cache_read_input_per_1m": 0.3,
    "cache_write_input_per_1m": 3.75,
    "output_per_1m": 15.0,
}
PRICE_ENV = {
    "LLM_PRICE_INPUT_PER_1M": "3",
    "LLM_PRICE_CACHE_READ_PER_1M": "0.3",
    "LLM_PRICE_CACHE_WRITE_PER_1M": "3.75",
    "LLM_PRICE_OUTPUT_PER_1M": "15",
}
MODEL = {"base_url": "http://x", "model": "m", "api": "anthropic_messages"}


def _usage_record(std=0, read=0, write=0, out=0, *, status="reported", seconds=1.5):
    return {
        "started_at": "2026-10-01T00:00:00.000Z",
        "ended_at": "2026-10-01T00:00:01.500Z",
        "duration_seconds": seconds,
        "http_status": 200,
        "usage_status": status,
        "usage": {
            "input_tokens_standard": std,
            "input_tokens_cache_read": read,
            "input_tokens_cache_write": write,
            "output_tokens": out,
        } if status == "reported" else None,
    }


def _write_run(run_dir: Path, records, tools=None, raw_lines=()):
    out = run_dir / "harness_output"
    out.mkdir(parents=True, exist_ok=True)
    with open(out / T.USAGE_NAME, "w") as f:
        for rec in records:
            f.write(json.dumps(rec) + "\n")
        for line in raw_lines:
            f.write(line + "\n")
    if tools is not None:
        with open(out / T.TOOLS_NAME, "w") as f:
            for row in tools:
                f.write(json.dumps(row) + "\n")
    return run_dir


def _clear_price_env(monkeypatch):
    for name, _ in C.LLM_PRICE_ENV_VARS:
        monkeypatch.delenv(name, raising=False)


# ---------------------------------------------------------------------------
# parsing and pricing
# ---------------------------------------------------------------------------


def test_request_rows_keep_missing_and_unreadable_requests(tmp_path):
    run = _write_run(
        tmp_path / "run",
        [_usage_record(100, 1000, 50, 20), _usage_record(status="missing", seconds=2.0)],
        raw_lines=['{"torn": '],
    )
    rows = T.request_rows(run / "harness_output" / T.USAGE_NAME)
    assert [r["usage_status"] for r in rows] == ["reported", "missing", "unreadable"]
    assert rows[1]["output_tokens"] == 0 and rows[2]["input_tokens_standard"] == 0
    assert all(r["cost"] is None for r in rows)

    summary = T.summarize(rows)
    assert summary["requests"] == 3
    assert summary["input_tokens"] == 1150  # all three input categories
    assert summary["output_tokens"] == 20
    assert summary["request_seconds"] == pytest.approx(3.5)
    assert summary["usage_status"] == {"reported": 1, "missing": 1, "unreadable": 1}
    assert summary["cost"] is None and summary["priced"] is False


def test_priced_cost_uses_each_token_category(tmp_path):
    run = _write_run(tmp_path / "run", [_usage_record(1_000_000, 1_000_000, 1_000_000, 1_000_000)])
    _, _, summary = T.collect(run, pricing=PRICING)
    assert summary["cost"] == pytest.approx(3.0 + 0.3 + 3.75 + 15.0)
    assert T.format_cost(summary["cost"]) == "$22.05"


def test_unpriced_is_never_zero(tmp_path):
    run = _write_run(tmp_path / "run", [_usage_record(10, 0, 0, 5)])
    _, _, summary = T.collect(run)
    assert summary["cost"] is None
    assert T.format_cost(summary["cost"]) == "unpriced"
    assert "unpriced" in T.describe(summary)


def test_merge_is_unpriced_if_any_spending_part_is(tmp_path):
    priced = {**T.empty_summary(True), "requests": 1, "cost": 1.5}
    unpriced = {**T.empty_summary(False), "requests": 2}
    idle_unpriced = T.empty_summary(False)
    assert T.merge([priced, idle_unpriced])["cost"] == pytest.approx(1.5)
    assert T.merge([priced, unpriced])["cost"] is None
    assert T.merge([unpriced])["cost"] is None
    assert T.merge([])["cost"] is None


def test_reprice_recomputes_from_tokens():
    s = {**T.empty_summary(False), "requests": 1, "output_tokens": 1_000_000}
    assert T.reprice(s, PRICING)["cost"] == pytest.approx(15.0)
    assert T.reprice(s, None)["cost"] is None


def test_llm_pricing_none_full_and_partial(monkeypatch):
    _clear_price_env(monkeypatch)
    assert C.llm_pricing() is None
    for name, value in PRICE_ENV.items():
        monkeypatch.setenv(name, value)
    assert C.llm_pricing() == PRICING
    monkeypatch.delenv("LLM_PRICE_OUTPUT_PER_1M")
    with pytest.raises(C.ConfigError, match="LLM_PRICE_OUTPUT_PER_1M"):
        C.llm_pricing()
    monkeypatch.setenv("LLM_PRICE_OUTPUT_PER_1M", "lots")
    with pytest.raises(C.ConfigError, match="must be a number"):
        C.llm_pricing()


def test_llm_env_carries_pricing_only_when_set(monkeypatch):
    monkeypatch.setenv("LLM_BASE_URL", "http://x")
    monkeypatch.setenv("LLM_MODEL", "m")
    monkeypatch.setenv("LLM_API_KEY", "k")
    _clear_price_env(monkeypatch)
    assert "pricing" not in C.llm_env()
    for name, value in PRICE_ENV.items():
        monkeypatch.setenv(name, value)
    assert C.llm_env()["pricing"] == PRICING


def test_automaton_config_receives_the_price_table():
    cfg = S.build_automaton_config({**MODEL, "pricing": PRICING})
    cost = cfg.get_model("llm")["cost"]
    assert cost["output_per_token"] == pytest.approx(15.0 / 1_000_000)
    assert cost["cache_write_input_per_token"] == pytest.approx(3.75 / 1_000_000)
    assert S.build_automaton_config(MODEL).get_model("llm").get("cost") is None


# ---------------------------------------------------------------------------
# OpenCode tool extraction
# ---------------------------------------------------------------------------


def _fake_db(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path))
    conn.execute("CREATE TABLE session (id text, parent_id text, time_updated integer)")
    conn.execute(
        "CREATE TABLE part (id text, message_id text, session_id text, "
        "time_created integer, time_updated integer, data text)"
    )
    conn.executemany("INSERT INTO session VALUES (?, ?, ?)", [
        ("ses_main", None, 1), ("ses_child", "ses_main", 2),
    ])

    def tool(pid, sid, name, start, end, status="completed", **state):
        data = {"type": "tool", "tool": name, "callID": f"c{pid}",
                "state": {"status": status, "input": state.pop("input", {}),
                          "title": "t", "time": {"start": start, "end": end}, **state}}
        return (pid, "msg", sid, start, end, json.dumps(data))

    rows = [
        tool("p1", "ses_main", "bash", 1_000, 4_000, input={"command": "make -j8"}),
        tool("p2", "ses_main", "task", 5_000, 65_000,
             input={"description": "explore", "subagent_type": "general"},
             metadata={"sessionId": "ses_child"}),
        tool("p3", "ses_child", "read", 6_000, 6_500, input={"filePath": "/src/a.f90"}),
        tool("p4", "ses_main", "bash", 70_000, 71_000, status="error", error="exit 2"),
        ("p5", "msg", "ses_main", 72_000, 72_000, json.dumps({"type": "text", "text": "hi"})),
        ("p6", "msg", "ses_main", 73_000, 73_000, "not json"),
    ]
    conn.executemany("INSERT INTO part VALUES (?, ?, ?, ?, ?, ?)", rows)
    conn.commit()
    conn.close()
    return path


def test_extract_tools_reads_calls_subagents_and_errors(tmp_path):
    rows = T.extract_tools(_fake_db(tmp_path / "opencode.db"))
    assert [r["part_id"] for r in rows] == ["p1", "p2", "p3", "p4"]
    by = {r["part_id"]: r for r in rows}
    assert by["p1"]["duration_seconds"] == pytest.approx(3.0)
    assert by["p1"]["input"] == "make -j8"
    assert by["p2"]["child_session_id"] == "ses_child"
    assert by["p2"]["input"].startswith("[general]")
    assert by["p3"]["subagent"] is True and by["p3"]["parent_session_id"] == "ses_main"
    assert by["p4"]["status"] == "error" and by["p4"]["error"] == "exit 2"


def test_extract_tools_since_ms_keeps_only_this_segment(tmp_path):
    rows = T.extract_tools(_fake_db(tmp_path / "opencode.db"), since_ms=60_000)
    assert [r["part_id"] for r in rows] == ["p4"]


def test_extract_tools_on_a_missing_store_is_empty(tmp_path):
    assert T.extract_tools(tmp_path / "nope.db") == []


def test_extractor_cli_always_exits_zero(tmp_path):
    ext = T._extractor()
    db = _fake_db(tmp_path / "opencode.db")
    dest = tmp_path / "out" / "tools.jsonl"
    assert ext.main([str(db), str(dest), "--since-ms", "5000"]) == 0
    assert len(dest.read_text().splitlines()) == 3
    assert ext.main([str(tmp_path / "missing.db"), str(tmp_path / "x.jsonl")]) == 0
    assert ext.main([]) == 0
    broken = tmp_path / "broken.db"
    broken.write_text("not sqlite")
    assert ext.main([str(broken), str(tmp_path / "y.jsonl")]) == 0


def test_tool_summary_dedupes_by_part_id():
    row = {"part_id": "p", "tool": "bash", "duration_seconds": 2.0, "status": "completed"}
    out = T.summarize_tools([row, row, {**row, "part_id": "q", "status": "error"}])
    assert out["calls"] == 2 and out["errors"] == 1
    assert out["by_tool"]["bash"] == {"count": 2, "seconds": 4.0, "errors": 1}


def test_collect_falls_back_to_the_host_store_when_tools_jsonl_is_missing(tmp_path):
    run = _write_run(tmp_path / "run", [_usage_record(1, 0, 0, 1)])
    (run / "harness_output" / "tools_since_ms.txt").write_text("60000\n")
    db = _fake_db(tmp_path / "rt" / "opencode.db")
    _, tools, summary = T.collect(run, opencode_db=db)
    assert [t["part_id"] for t in tools] == ["p4"]  # since-ms from the harness file
    _, tools, _ = T.collect(run, opencode_db=db, since_ms=0)
    assert len(tools) == 4
    assert summary["tools"]["errors"] == 1


# ---------------------------------------------------------------------------
# persistence
# ---------------------------------------------------------------------------


def test_record_run_keep_writes_and_no_keep_writes_nothing(tmp_path):
    run = _write_run(tmp_path / "run", [_usage_record(10, 0, 0, 5)],
                     tools=[{"part_id": "a", "tool": "bash", "duration_seconds": 4.0}])
    stage = tmp_path / "screen"
    summary, label = T.record_run(stage, "abc", run, keep=True, pricing=PRICING,
                                  agent_seconds=12.5, label_prefix="attempt",
                                  meta={"stage": "screen"})
    assert label and label.startswith("attempt-")
    dest = stage / "telemetry" / "abc" / label
    for name in (T.SUMMARY_NAME, T.USAGE_NAME, T.REQUESTS_NAME, T.TOOLS_NAME):
        assert (dest / name).is_file()
    stored = json.loads((dest / T.SUMMARY_NAME).read_text())
    assert stored["agent_seconds"] == 12.5 and stored["meta"] == {"stage": "screen"}
    assert stored["tools"]["by_tool"]["bash"]["seconds"] == 4.0
    assert summary["cost"] == pytest.approx(stored["cost"])

    _, label2 = T.record_run(stage, "abc", run, keep=True)
    assert label2 != label  # same-second runs never collide
    assert len(T.load_runs(stage)) == 2 and len(T.load_runs(stage, "abc")) == 2

    other = tmp_path / "rank"
    summary, label = T.record_run(other, "abc", run, keep=False)
    assert label is None and summary["requests"] == 1
    assert not (other / "telemetry").exists()


def test_record_run_never_raises(tmp_path):
    summary, label = T.record_run(tmp_path / "s", "x", tmp_path / "no-run", keep=True)
    assert summary["requests"] == 0
    assert label is not None  # an empty run is still a run


def test_stage_usage_prefers_telemetry_and_fills_gaps_from_records(tmp_path):
    run = _write_run(tmp_path / "run", [_usage_record(10, 0, 0, 5)])
    stage = tmp_path / "screen"
    T.record_run(stage, "a", run, keep=True)
    T.record_run(stage, "a", run, keep=True)  # a retry: both count
    out = T.stage_usage(stage, {"a": {"requests": 99}, "b": {"requests": 3}})
    assert out["source"] == "telemetry+records"
    assert out["usage"]["requests"] == 1 + 1 + 3
    assert out["items"] == 2 and out["runs"] == 3
    assert T.stage_usage(tmp_path / "none")["source"] == "none"


# ---------------------------------------------------------------------------
# configuration and drift
# ---------------------------------------------------------------------------


def _cfg(tmp_path, **execution):
    (tmp_path / "repo").mkdir(exist_ok=True)
    (tmp_path / "image.sqfs").touch()
    path = tmp_path / "mine.yaml"
    path.write_text(yaml.safe_dump({
        "run": {"id": "t"},
        "codebase": {"name": "Demo", "repo": "repo"},
        "container": {"image": "image.sqfs"},
        "execution": {"scratch_dir": str(tmp_path / "scratch"), **execution},
    }))
    (tmp_path / "scratch").mkdir(exist_ok=True)
    return path


def test_keep_telemetry_defaults_on_and_is_overridable(tmp_path):
    path = _cfg(tmp_path)
    assert C.load(path).execution.keep_telemetry is True
    assert C.load(path, overrides={"execution.keep_telemetry": False}).execution.keep_telemetry is False
    args = cli.build_parser().parse_args(["screen", "--config", str(path), "--no-keep-telemetry"])
    assert cli._collect_overrides(args)["execution.keep_telemetry"] is False
    args = cli.build_parser().parse_args(["screen", "--config", str(path)])
    assert "execution.keep_telemetry" not in cli._collect_overrides(args)


def test_pricing_never_blocks_and_keep_telemetry_only_warns():
    assert M._severity("model.pricing") == "exempt"
    assert M._severity("execution.keep_telemetry") == "warning"


# ---------------------------------------------------------------------------
# screen: telemetry is kept regardless of keep_logs
# ---------------------------------------------------------------------------


def _git(cwd, *args):
    return subprocess.run(["git", "-C", str(cwd), *args], check=True, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def _git_repo(root: Path):
    root.mkdir(parents=True, exist_ok=True)
    _git(root, "init", "--quiet", "-b", "main")
    _git(root, "config", "user.email", "t@e.invalid")
    _git(root, "config", "user.name", "T")
    _git(root, "config", "commit.gpgsign", "false")
    (root / "a.txt").write_text("one\n")
    _git(root, "add", "-A")
    _git(root, "commit", "--quiet", "-m", "parent")
    parent = _git(root, "rev-parse", "HEAD").strip()
    (root / "a.txt").write_text("one\ntwo\n")
    _git(root, "add", "-A")
    _git(root, "commit", "--quiet", "-m", "change")
    return parent, _git(root, "rev-parse", "HEAD").strip()


def _fake_agent(records, *, ok):
    def run_agent(cfg, *, work_dir, run_dir, **_):
        run_dir.mkdir(parents=True, exist_ok=True)
        _write_run(run_dir, records,
                   tools=[{"part_id": "x", "tool": "bash", "duration_seconds": 1.0}])
        execution = SimpleNamespace(success=ok, failure_detail="" if ok else "boom",
                                    dry_run=False, budget_exhausted=False)
        return S.AgentRun(execution=execution, work_dir=work_dir, run_dir=run_dir)
    return run_agent


@pytest.mark.parametrize("keep_telemetry", [True, False])
def test_screen_keeps_failed_attempt_telemetry_with_keep_logs_none(
    tmp_path, monkeypatch, keep_telemetry
):
    parent, sha = _git_repo(tmp_path / "repo")
    cfg = C.load(_cfg(tmp_path, keep_logs="none", keep_telemetry=keep_telemetry))
    monkeypatch.setattr(S, "run_agent", _fake_agent([_usage_record(7, 0, 0, 3)], ok=False))
    pack = prompts_mod.load_pack(None)
    worker = SCR.make_worker(cfg, pack, {**MODEL, "pricing": PRICING})
    commit = repo_mod.Commit(sha=sha, parent=parent, subject="change")
    result = worker(commit)
    assert result.status == "failed"
    assert not (cfg.screen_dir / "logs").exists()  # keep_logs: none honoured

    runs = T.load_runs(cfg.screen_dir)
    if keep_telemetry:
        assert len(runs) == 1 and runs[0]["item"] == commit.short
        assert runs[0]["meta"]["ok"] is False
        assert runs[0]["agent_seconds"] is not None
    else:
        assert runs == []
    attempt = [json.loads(line) for line in SCR.attempts_path(cfg).read_text().splitlines()][-1]
    assert attempt["usage"]["requests"] == 1 and attempt["usage"]["input_tokens"] == 7
    assert attempt["usage"]["cost"] == pytest.approx((7 * 3 + 3 * 15) / 1e6)

    stats = SCR.summarize(cfg)  # no summaries yet, but spend was real
    spend = T.stage_usage(cfg.screen_dir)
    assert spend["usage"]["requests"] == (1 if keep_telemetry else 0)
    assert stats["screened"] == 0


# ---------------------------------------------------------------------------
# build: segments, records, summary
# ---------------------------------------------------------------------------


def _seg(label, requests, cost=None, seconds=10.0):
    usage = {**T.empty_summary(cost is not None), "requests": requests,
             "output_tokens": requests, "cost": cost, "agent_seconds": seconds}
    return SV.Segment(model_id="m", seconds=seconds, usage=usage, telemetry=label)


def test_segment_usage_survives_save_and_resume(tmp_path):
    repo = tmp_path / "repo"
    parent, sha = _git_repo(repo)
    build_dir = tmp_path / "build"
    (repo / "a.txt").write_text("edited\n")
    SV.save_agent_state(
        build_dir, task_id="t", sha=sha, parent_sha=parent, state="awaiting_check",
        tree=repo, session_store=None, session_id="", draft_deliverables={},
        cumulative_seconds=10.0, segments=[_seg("seg01-x", 3, 0.5)],
    )
    loaded = SV.load_saved_state(build_dir, "t")
    assert loaded is not None
    (seg,) = loaded.segments
    assert seg.telemetry == "seg01-x"
    assert seg.usage["requests"] == 3 and seg.usage["cost"] == 0.5


def test_old_segment_records_without_usage_still_load():
    seg = SV.Segment.from_dict({"model_id": "m", "seconds": 5})
    assert seg.usage == {} and seg.telemetry == ""
    assert SV.Segment.from_dict({"usage": "garbage"}).usage == {}
    assert SV.Segment.from_dict(seg.to_dict()) == seg


def test_record_usage_fields_counts_included_discarded_and_unclaimed(tmp_path):
    build_dir = tmp_path / "build"
    run = _write_run(tmp_path / "run", [_usage_record(1, 0, 0, 1)])
    # Telemetry dirs: seg01 (included), old (discarded segment), orphan
    # (unrecorded, e.g. a save that was abandoned), claimed (an earlier attempt).
    for label in ("seg01-a", "seg01-old", "seg01-orphan", "seg01-claimed"):
        T.record_run(build_dir, "t", run, keep=True, label=label)
    prior = [
        {"task_id": "t", "status": "failed", "segment_labels": ["seg01-claimed"]},
        {"task_id": "other", "status": "failed", "segment_labels": ["seg01-orphan"]},
    ]
    fields = B.record_usage_fields(
        build_dir, "t", [_seg("seg01-a", 2, 0.25)], [_seg("seg01-old", 4, 1.0)], prior,
    )
    assert fields["segment_labels"] == ["seg01-a"]
    assert fields["usage"]["requests"] == 2 and fields["usage"]["cost"] == 0.25
    assert fields["discarded_labels"] == ["seg01-old", "seg01-orphan"]
    assert fields["usage_discarded"]["requests"] == 4 + 1
    assert fields["usage_discarded"]["cost"] is None  # the orphan was unpriced

    # Once recorded as discarded, a label is not charged again.
    again = B.record_usage_fields(build_dir, "t", [], [], prior + [{"task_id": "t", "status": "ok", **fields}])
    assert "usage_discarded" not in again
    # An unfinished record's labels are not final: a later record still counts
    # them (here, as discarded, since this outcome does not include them).
    later = B.record_usage_fields(
        build_dir, "t", [], [],
        [{"task_id": "t", "status": "unfinished", "segment_labels": ["seg01-a"]},
         {"task_id": "t", "discarded_labels": ["seg01-old", "seg01-orphan", "seg01-claimed"]}],
    )
    assert later["discarded_labels"] == ["seg01-a"]


def test_build_summarize_reports_stage_spend(tmp_path):
    cfg = C.load(_cfg(tmp_path))
    mp = B.manifest_path(cfg)
    priced = lambda n, c: {**T.empty_summary(True), "requests": n, "cost": c}  # noqa: E731
    B.append_manifest(mp, {"task_id": "a", "status": "failed", "usage": priced(2, 1.0)})
    B.append_manifest(mp, {"task_id": "a", "status": "ok", "usage": priced(3, 2.0),
                           "usage_discarded": priced(1, 0.5)})
    B.append_manifest(mp, {"task_id": "b", "status": "unfinished", "usage": priced(4, 4.0)})
    B.append_manifest(mp, {"task_id": "c", "status": "ok"})  # predates telemetry
    stats = B.summarize(cfg)
    assert stats["usage_source"] == "records"
    assert stats["usage"]["requests"] == 2 + 3 + 1 + 4
    assert stats["usage"]["cost"] == pytest.approx(7.5)

    run = _write_run(tmp_path / "run", [_usage_record(1, 0, 0, 1)])
    T.record_run(cfg.build_dir, "a", run, keep=True)
    stats = B.summarize(cfg)
    assert stats["usage_source"] == "telemetry+records"
    assert stats["usage"]["requests"] == 1 + 4  # a from telemetry, b from records
    assert stats["usage"]["cost"] is None  # the telemetry run was unpriced


def test_build_prompt_does_not_carry_usage(tmp_path):
    cfg = C.load(_cfg(tmp_path))
    pack = prompts_mod.load_pack(None)
    summary = {"sha": "a" * 40, "one_line": "x", "usage": {"requests": 12345}}
    prompt = B._compose_prompt(cfg, pack, {"sha": "a" * 40}, summary)
    assert "12345" not in prompt


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def test_usage_command_needs_no_credentials(tmp_path, monkeypatch, capsys):
    for name in ("LLM_BASE_URL", "LLM_MODEL", "LLM_API_KEY"):
        monkeypatch.delenv(name, raising=False)
    _clear_price_env(monkeypatch)
    path = _cfg(tmp_path)
    cfg = C.load(path)
    run = _write_run(tmp_path / "run", [_usage_record(10, 20, 30, 40)],
                     tools=[{"part_id": "a", "tool": "bash", "duration_seconds": 9.0},
                            {"part_id": "b", "tool": "read", "duration_seconds": 1.0}])
    T.record_run(cfg.screen_dir, "abc", run, keep=True, agent_seconds=30.0)
    T.record_run(cfg.rank_dir, "t", run, keep=True)
    T.record_run(cfg.build_dir, "task-1", run, keep=True, pricing=PRICING)

    assert cli.main(["usage", "--config", str(path), "--json"]) == 0
    data = json.loads(capsys.readouterr().out)
    assert data["stages"]["screen"]["usage"]["input_tokens"] == 60
    assert data["stages"]["screen"]["usage"]["cost"] is None
    assert data["stages"]["build"]["usage"]["cost"] is not None
    assert data["total"]["requests"] == 3 and data["total"]["cost"] is None

    assert cli.main(["usage", "--config", str(path)]) == 0
    text = capsys.readouterr().out
    assert "unpriced" in text and "bash" in text and "agent wall seconds" in text

    for name, value in PRICE_ENV.items():
        monkeypatch.setenv(name, value)
    assert cli.main(["usage", "--config", str(path), "--json", "--reprice"]) == 0
    data = json.loads(capsys.readouterr().out)
    assert data["total"]["cost"] == pytest.approx(3 * (10 * 3 + 20 * 0.3 + 30 * 3.75 + 40 * 15) / 1e6)

    monkeypatch.delenv("LLM_PRICE_OUTPUT_PER_1M")
    assert cli.main(["usage", "--config", str(path), "--reprice"]) == 1


def test_build_worker_records_segment_usage_and_timing(tmp_path, monkeypatch):
    parent, sha = _git_repo(tmp_path / "repo")
    cfg = C.load(_cfg(tmp_path, keep_logs="none"))
    monkeypatch.setattr(S, "run_agent", _fake_agent([_usage_record(5, 0, 0, 2)], ok=False))
    worker = B.make_worker(cfg, prompts_mod.load_pack(None), {**MODEL, "pricing": PRICING})
    result = worker({"sha": sha, "one_line": "add two"})
    assert result.status == "failed"

    (record,) = B.read_manifest(B.manifest_path(cfg))
    tid = record["task_id"]
    assert record["usage"]["requests"] == 1
    assert record["usage"]["cost"] == pytest.approx((5 * 3 + 2 * 15) / 1e6)
    (label,) = record["segment_labels"]
    assert label.startswith("seg01-")
    assert (T.item_dir(cfg.build_dir, tid) / label / T.SUMMARY_NAME).is_file()
    assert "usage_discarded" not in record
    assert set(record["timing"]) >= {"agent_seconds", "setup_seconds"}
    assert B.summarize(cfg)["usage"]["requests"] == 1


def test_legacy_records_count_requests_but_not_their_zero_tokens():
    from abc_mine import telemetry as T

    legacy = {"requests": 7, "input_tokens": 0, "output_tokens": 0}
    new = {"requests": 2, "input_tokens_standard": 3, "input_tokens_cache_read": 10,
           "input_tokens_cache_write": 1, "output_tokens": 5, "input_tokens": 14,
           "cost": 0.5}
    total = T.merge([legacy, new])
    assert total["requests"] == 9
    assert total["requests_tokens_unknown"] == 7
    assert total["input_tokens_cache_read"] == 10
    assert total["cost"] is None
    assert T.merge([new])["requests_tokens_unknown"] == 0


def test_tool_duration_runs_from_part_creation_not_state_start(tmp_path):
    # OpenCode 1.18 sets state.time.start just before end; the part row's
    # time_created is when the call actually began.
    db = tmp_path / "opencode.db"
    conn = sqlite3.connect(str(db))
    conn.execute("CREATE TABLE session (id text, parent_id text, time_updated integer)")
    conn.execute("CREATE TABLE part (id text, message_id text, session_id text, "
                 "time_created integer, time_updated integer, data text)")
    conn.execute("INSERT INTO session VALUES ('ses_main', NULL, 1)")
    data = {"type": "tool", "tool": "bash", "callID": "c1",
            "state": {"status": "completed", "input": {"command": "make"},
                      "time": {"start": 22_997, "end": 23_000}}}
    conn.execute("INSERT INTO part VALUES ('p1', 'm', 'ses_main', 1000, 23000, ?)",
                 (json.dumps(data),))
    conn.commit()
    conn.close()
    (row,) = T.extract_tools(db)
    assert row["start_ms"] == 1000
    assert row["duration_seconds"] == pytest.approx(22.0)
