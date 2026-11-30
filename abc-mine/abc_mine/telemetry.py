"""Per-item usage, spend, and wall-time telemetry for every agent run.

Each agent run leaves two raw records in its harness output directory:

- ``usage.jsonl`` — one record per upstream model request, written by
  automaton's model proxy (tokens straight from the API, plus timings);
- ``tools.jsonl`` — one row per tool call, copied out of OpenCode's session
  store by the harness on exit (see ``harness/opencode_tools.py``).

This module turns them into per-request rows, per-tool rows, and one summary,
and persists all of it durably per item under the stage's ``telemetry/``
directory — independently of ``execution.keep_logs``, because spend is real
money and the transcripts that would otherwise carry it are deleted for
successful items by default.

Layout::

    <stage dir>/telemetry/<item id>/<run label>/
        usage.jsonl     raw proxy records (verbatim copy)
        requests.jsonl  one normalized row per model request
        tools.jsonl     one row per tool call
        summary.json    totals for this run

Cost is computed here from token counts and the run's prices
(``LLM_PRICE_*``), so it can be recomputed later; with no prices it is
``None`` ("unpriced"), never a misleading zero.
"""

from __future__ import annotations

import importlib.util
import json
import shutil
import time
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

#: The four billed token categories, in the proxy's normalized naming.
TOKEN_KEYS = (
    "input_tokens_standard",
    "input_tokens_cache_read",
    "input_tokens_cache_write",
    "output_tokens",
)

#: Rate key (USD per 1M tokens) for each token category.
RATE_KEYS = {
    "input_tokens_standard": "input_per_1m",
    "input_tokens_cache_read": "cache_read_input_per_1m",
    "input_tokens_cache_write": "cache_write_input_per_1m",
    "output_tokens": "output_per_1m",
}

#: Directory name, under a stage directory, holding telemetry.
TELEMETRY_DIRNAME = "telemetry"

SUMMARY_NAME = "summary.json"
USAGE_NAME = "usage.jsonl"
REQUESTS_NAME = "requests.jsonl"
TOOLS_NAME = "tools.jsonl"

#: Numeric summary fields that add across runs.
_SUM_KEYS = TOKEN_KEYS + (
    "reasoning_tokens",
    "input_tokens",
    "total_tokens",
    "requests",
    "request_seconds",
)

_EXTRACTOR = Path(__file__).resolve().parent / "harness" / "opencode_tools.py"


def _extractor() -> Any:
    """Load the harness's standalone tool extractor (shared with the container)."""
    spec = importlib.util.spec_from_file_location("lbm_opencode_tools", _EXTRACTOR)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def extract_tools(db: Path, since_ms: int | None = None) -> list[dict[str, Any]]:
    """Return tool-call rows from an OpenCode store (see ``opencode_tools.extract``)."""
    return _extractor().extract(Path(db), since_ms)


# -- parsing -----------------------------------------------------------------


def _int(value: Any) -> int:
    if isinstance(value, bool):
        return 0
    if isinstance(value, (int, float)):
        return int(value)
    return 0


def _read_jsonl(path: Path) -> list[Any]:
    """Return each line of ``path`` parsed, or ``None`` for an unparseable line."""
    out: list[Any] = []
    if not Path(path).is_file():
        return out
    with open(path, errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                out.append(None)
    return out


def request_cost(row: Mapping[str, Any], pricing: Mapping[str, Any] | None) -> float | None:
    """Return the USD cost of one request's tokens, or ``None`` when unpriced."""
    if not pricing:
        return None
    total = 0.0
    for key, rate in RATE_KEYS.items():
        total += _int(row.get(key)) * float(pricing.get(rate) or 0.0) / 1_000_000
    return total


def request_rows(
    usage_path: Path, pricing: Mapping[str, Any] | None = None
) -> list[dict[str, Any]]:
    """Parse a proxy ``usage.jsonl`` into one normalized row per model request.

    Records without usage (``missing``, ``malformed``, ``not_applicable``) are
    kept as rows with zero tokens, so request counts and timings stay honest; a
    torn line is kept as ``usage_status: unreadable``.
    """
    rows: list[dict[str, Any]] = []
    for index, record in enumerate(_read_jsonl(usage_path)):
        if not isinstance(record, dict):
            row: dict[str, Any] = {"index": index, "usage_status": "unreadable"}
            row.update({key: 0 for key in TOKEN_KEYS})
            row["reasoning_tokens"] = 0
            row["cost"] = request_cost(row, pricing)
            rows.append(row)
            continue
        usage = record.get("usage") if isinstance(record.get("usage"), dict) else {}
        row = {
            "index": index,
            "started_at": record.get("started_at"),
            "ended_at": record.get("ended_at"),
            "duration_seconds": record.get("duration_seconds"),
            "http_status": record.get("http_status"),
            "usage_status": str(record.get("usage_status") or ("reported" if usage else "missing")),
            "endpoint": record.get("endpoint"),
            "model": record.get("model"),
        }
        for key in TOKEN_KEYS:
            row[key] = _int(usage.get(key))
        row["reasoning_tokens"] = _int(usage.get("reasoning_tokens"))
        row["cost"] = request_cost(row, pricing)
        rows.append(row)
    return rows


def tool_rows(path: Path) -> list[dict[str, Any]]:
    """Read a ``tools.jsonl`` written by the extractor (bad lines skipped)."""
    return [r for r in _read_jsonl(path) if isinstance(r, dict)]


# -- summaries ---------------------------------------------------------------


def empty_summary(priced: bool = False) -> dict[str, Any]:
    """Return a zeroed summary."""
    summary: dict[str, Any] = {key: 0 for key in _SUM_KEYS}
    summary["request_seconds"] = 0.0
    summary["usage_status"] = {}
    summary["cost"] = 0.0 if priced else None
    summary["currency"] = "USD"
    summary["priced"] = priced
    summary["agent_seconds"] = None
    summary["tools"] = {"calls": 0, "errors": 0, "seconds": 0.0, "by_tool": {}}
    return summary


def summarize(
    requests: Sequence[Mapping[str, Any]],
    tools: Sequence[Mapping[str, Any]] = (),
    *,
    pricing: Mapping[str, Any] | None = None,
    agent_seconds: float | None = None,
) -> dict[str, Any]:
    """Summarize one run's request and tool rows.

    ``input_tokens`` is the total across the three input categories, and
    ``requests``/``input_tokens``/``output_tokens`` keep the names older
    readers expect.
    """
    summary = empty_summary(priced=bool(pricing))
    summary["requests"] = len(requests)
    for row in requests:
        status = str(row.get("usage_status") or "missing")
        summary["usage_status"][status] = summary["usage_status"].get(status, 0) + 1
        for key in TOKEN_KEYS + ("reasoning_tokens",):
            summary[key] += _int(row.get(key))
        duration = row.get("duration_seconds")
        if isinstance(duration, (int, float)) and not isinstance(duration, bool):
            summary["request_seconds"] += float(duration)
    summary["input_tokens"] = (
        summary["input_tokens_standard"]
        + summary["input_tokens_cache_read"]
        + summary["input_tokens_cache_write"]
    )
    summary["total_tokens"] = summary["input_tokens"] + summary["output_tokens"]
    summary["request_seconds"] = round(summary["request_seconds"], 3)
    summary["cost"] = request_cost(summary, pricing)
    starts = sorted(str(r["started_at"]) for r in requests if r.get("started_at"))
    ends = sorted(str(r["ended_at"]) for r in requests if r.get("ended_at"))
    if starts:
        summary["first_request_at"] = starts[0]
    if ends:
        summary["last_request_at"] = ends[-1]
    if agent_seconds is not None:
        summary["agent_seconds"] = round(float(agent_seconds), 3)
    summary["tools"] = summarize_tools(tools)
    return summary


def summarize_tools(tools: Iterable[Mapping[str, Any]]) -> dict[str, Any]:
    """Return per-tool totals: calls, seconds, errors."""
    out: dict[str, Any] = {"calls": 0, "errors": 0, "seconds": 0.0, "by_tool": {}}
    seen: set[Any] = set()
    for row in tools:
        key = row.get("part_id")
        if key is not None:
            if key in seen:
                continue
            seen.add(key)
        name = str(row.get("tool") or "?")
        slot = out["by_tool"].setdefault(name, {"count": 0, "seconds": 0.0, "errors": 0})
        seconds = row.get("duration_seconds")
        seconds = float(seconds) if isinstance(seconds, (int, float)) else 0.0
        error = row.get("status") == "error"
        slot["count"] += 1
        slot["seconds"] = round(slot["seconds"] + seconds, 3)
        slot["errors"] += int(error)
        out["calls"] += 1
        out["errors"] += int(error)
        out["seconds"] += seconds
    out["seconds"] = round(out["seconds"], 3)
    return out


def merge(summaries: Iterable[Mapping[str, Any] | None]) -> dict[str, Any]:
    """Add summaries together.

    Cost is ``None`` (unpriced) if any run that made requests was unpriced. Old
    summaries that carry only ``requests``/``input_tokens``/``output_tokens``
    were written by a reader that always saw zero tokens, so only their request
    count is used; those requests are tallied in ``requests_tokens_unknown``.
    """
    total = empty_summary(priced=True)
    total["agent_seconds"] = 0.0
    total["requests_tokens_unknown"] = 0
    cost: float | None = 0.0
    priced_seen = False
    any_agent = False
    for s in summaries:
        if not s:
            continue
        if not any(key in s for key in TOKEN_KEYS[:3]):
            total["requests"] += _int(s.get("requests"))
            total["requests_tokens_unknown"] += _int(s.get("requests"))
            if _int(s.get("requests")):
                cost = None
            continue
        total["requests_tokens_unknown"] += _int(s.get("requests_tokens_unknown"))
        for key in _SUM_KEYS:
            value = s.get(key)
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                total[key] += value
        for status, n in (s.get("usage_status") or {}).items():
            total["usage_status"][status] = total["usage_status"].get(status, 0) + _int(n)
        if isinstance(s.get("agent_seconds"), (int, float)):
            total["agent_seconds"] += float(s["agent_seconds"])
            any_agent = True
        part_cost = s.get("cost")
        if isinstance(part_cost, (int, float)) and not isinstance(part_cost, bool):
            priced_seen = True
            if cost is not None:
                cost += float(part_cost)
        elif _int(s.get("requests")):
            cost = None
        for bound, pick in (("first_request_at", min), ("last_request_at", max)):
            if s.get(bound):
                total[bound] = pick(filter(None, (total.get(bound), s[bound])))
        tools = s.get("tools") or {}
        for key in ("calls", "errors"):
            total["tools"][key] += _int(tools.get(key))
        total["tools"]["seconds"] = round(
            total["tools"]["seconds"] + float(tools.get("seconds") or 0.0), 3
        )
        for name, slot in (tools.get("by_tool") or {}).items():
            dest = total["tools"]["by_tool"].setdefault(
                name, {"count": 0, "seconds": 0.0, "errors": 0}
            )
            dest["count"] += _int(slot.get("count"))
            dest["errors"] += _int(slot.get("errors"))
            dest["seconds"] = round(dest["seconds"] + float(slot.get("seconds") or 0.0), 3)
    total["cost"] = cost if priced_seen else None
    total["priced"] = total["cost"] is not None
    total["request_seconds"] = round(float(total["request_seconds"]), 3)
    total["agent_seconds"] = round(total["agent_seconds"], 3) if any_agent else None
    return total


def compact(summary: Mapping[str, Any] | None) -> dict[str, Any]:
    """Return just the token, cost, and time totals of ``summary`` (no tool detail)."""
    if not summary:
        return {}
    keys = _SUM_KEYS + ("cost", "agent_seconds")
    return {key: summary.get(key) for key in keys if key in summary}


def reprice(summary: Mapping[str, Any], pricing: Mapping[str, Any] | None) -> dict[str, Any]:
    """Return ``summary`` with its cost recomputed from its token totals."""
    out = dict(summary)
    out["cost"] = request_cost(summary, pricing)
    out["priced"] = bool(pricing)
    return out


def format_cost(cost: float | None) -> str:
    """Render a cost for humans: ``$1.23`` or ``unpriced``."""
    return "unpriced" if cost is None else f"${cost:,.2f}"


def describe(summary: Mapping[str, Any]) -> str:
    """Return a one-line human rendering of a summary."""
    return (
        f"{_int(summary.get('requests'))} requests, "
        f"{_int(summary.get('input_tokens_standard')):,} in + "
        f"{_int(summary.get('input_tokens_cache_read')):,} cache-read + "
        f"{_int(summary.get('input_tokens_cache_write')):,} cache-write / "
        f"{_int(summary.get('output_tokens')):,} out tokens, "
        f"cost {format_cost(summary.get('cost'))}"
    )


# -- collection and persistence ----------------------------------------------


def collect(
    run_dir: Path,
    *,
    pricing: Mapping[str, Any] | None = None,
    agent_seconds: float | None = None,
    opencode_db: Path | None = None,
    since_ms: int | None = None,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, Any]]:
    """Read one agent run's telemetry: ``(requests, tools, summary)``.

    Tool rows come from the harness's ``tools.jsonl``; if the harness never got
    to write it (the container was killed) and a host-visible ``opencode_db``
    is given, they are extracted from it here, filtered to ``since_ms``.
    """
    output = Path(run_dir) / "harness_output"
    requests = request_rows(output / USAGE_NAME, pricing)
    tools_file = output / TOOLS_NAME
    tools: list[dict[str, Any]] = []
    if tools_file.is_file():
        tools = tool_rows(tools_file)
    elif opencode_db is not None and Path(opencode_db).is_file():
        if since_ms is None:
            since_ms = _harness_since_ms(output)
        try:
            tools = extract_tools(Path(opencode_db), since_ms)
        except Exception:  # noqa: BLE001 - telemetry must never fail a run
            tools = []
    summary = summarize(requests, tools, pricing=pricing, agent_seconds=agent_seconds)
    return requests, tools, summary


def _harness_since_ms(output: Path) -> int | None:
    try:
        text = (output / "tools_since_ms.txt").read_text().strip()
    except OSError:
        return None
    return int(text) if text.isdigit() else None


def new_label(item_dir: Path, prefix: str = "run") -> str:
    """Return a fresh, sortable run label under ``item_dir``."""
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    label = f"{prefix}-{stamp}"
    n = 1
    while (Path(item_dir) / label).exists():
        n += 1
        label = f"{prefix}-{stamp}-{n}"
    return label


def item_dir(stage_dir: Path, item_id: str) -> Path:
    """Return ``<stage_dir>/telemetry/<item_id>``."""
    safe = str(item_id).replace("/", "_").replace(":", "_") or "item"
    return Path(stage_dir) / TELEMETRY_DIRNAME / safe


def write(
    dest: Path,
    *,
    run_dir: Path,
    requests: Sequence[Mapping[str, Any]],
    tools: Sequence[Mapping[str, Any]],
    summary: Mapping[str, Any],
    meta: Mapping[str, Any] | None = None,
) -> Path:
    """Write one run's telemetry into ``dest``."""
    dest = Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    raw = Path(run_dir) / "harness_output" / USAGE_NAME
    if raw.is_file():
        shutil.copy2(raw, dest / USAGE_NAME)
    for name, rows in ((REQUESTS_NAME, requests), (TOOLS_NAME, tools)):
        with open(dest / name, "w") as f:
            for row in rows:
                f.write(json.dumps(row, sort_keys=True) + "\n")
    body = dict(summary)
    if meta:
        body["meta"] = dict(meta)
    tmp = dest / (SUMMARY_NAME + ".tmp")
    tmp.write_text(json.dumps(body, indent=2, sort_keys=True) + "\n")
    tmp.replace(dest / SUMMARY_NAME)
    return dest


def record_run(
    stage_dir: Path,
    item_id: str,
    run_dir: Path,
    *,
    keep: bool,
    pricing: Mapping[str, Any] | None = None,
    agent_seconds: float | None = None,
    label: str | None = None,
    label_prefix: str = "run",
    meta: Mapping[str, Any] | None = None,
    opencode_db: Path | None = None,
    since_ms: int | None = None,
) -> tuple[dict[str, Any], str | None]:
    """Collect one run's telemetry and, if ``keep``, persist it.

    Returns ``(summary, label)``; ``label`` is ``None`` when nothing was
    written. Never raises: telemetry must not be the reason an item fails.
    """
    try:
        requests, tools, summary = collect(
            run_dir, pricing=pricing, agent_seconds=agent_seconds,
            opencode_db=opencode_db, since_ms=since_ms,
        )
    except Exception:  # noqa: BLE001
        return empty_summary(priced=bool(pricing)), None
    if not keep:
        return summary, None
    try:
        parent = item_dir(stage_dir, item_id)
        label = label or new_label(parent, label_prefix)
        write(parent / label, run_dir=run_dir, requests=requests, tools=tools,
              summary=summary, meta=meta)
    except Exception:  # noqa: BLE001
        return summary, None
    return summary, label


def read_usage(run_dir: Path, pricing: Mapping[str, Any] | None = None) -> dict[str, Any]:
    """Summarize a run's ``usage.jsonl`` (``{}`` when there is none)."""
    path = Path(run_dir) / "harness_output" / USAGE_NAME
    if not path.is_file():
        return {}
    return summarize(request_rows(path, pricing), pricing=pricing)


# -- reading back ------------------------------------------------------------


def load_runs(stage_dir: Path, item: str | None = None) -> list[dict[str, Any]]:
    """Return every persisted run summary under ``<stage_dir>/telemetry``.

    Each summary gains ``item`` and ``label`` keys naming where it came from.
    ``item`` restricts the result to one item's runs.
    """
    root = Path(stage_dir) / TELEMETRY_DIRNAME
    out: list[dict[str, Any]] = []
    if not root.is_dir():
        return out
    pattern = f"*/*/{SUMMARY_NAME}" if item is None else f"*/{SUMMARY_NAME}"
    base = root if item is None else item_dir(stage_dir, item)
    for path in sorted(base.glob(pattern)):
        try:
            data = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        if isinstance(data, dict):
            data["item"] = path.parent.parent.name
            data["label"] = path.parent.name
            out.append(data)
    return out


def top_tools(summary: Mapping[str, Any], n: int = 5) -> list[tuple[str, dict[str, Any]]]:
    """Return the ``n`` tools with the most total seconds."""
    by_tool = (summary.get("tools") or {}).get("by_tool") or {}
    return sorted(by_tool.items(), key=lambda kv: (-float(kv[1].get("seconds") or 0), kv[0]))[:n]


def stage_usage(
    stage_dir: Path,
    fallback: Mapping[str, Mapping[str, Any] | None] | None = None,
) -> dict[str, Any]:
    """Return a stage's total spend.

    Every persisted run under ``<stage_dir>/telemetry`` is summed, so failed,
    retried, and discarded runs all count. ``fallback`` maps item ids to the
    usage stored in the stage's own records; it is used for items that have no
    persisted telemetry (older runs, or ``keep_telemetry: false``) and can miss
    runs whose outcome was never recorded.
    """
    runs = load_runs(stage_dir)
    seen = {r["item"] for r in runs}
    extra = [
        dict(usage)
        for item, usage in (fallback or {}).items()
        if usage and item_dir(stage_dir, item).name not in seen
    ]
    if runs and extra:
        source = "telemetry+records"
    elif runs:
        source = "telemetry"
    else:
        source = "records" if extra else "none"
    return {
        "source": source,
        "items": len(seen) + len(extra),
        "runs": len(runs) + len(extra),
        "usage": merge(runs + extra),
    }
