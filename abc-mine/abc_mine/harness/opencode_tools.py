#!/usr/bin/env python3
"""Extract tool-call timings from an OpenCode session store.

Standard library only: this runs inside the agent container (from the harness,
on exit) and on the host (when the container was killed before it could run).

OpenCode keeps each tool call as a row of the ``part`` table whose JSON ``data``
is ``{"type": "tool", "tool": ..., "callID": ..., "state": {"status": ...,
"input": {...}, "title": ..., "time": {"start": ms, "end": ms}}}``. Sub-agent
sessions are rows of ``session`` with a ``parent_id``.

Usage::

    opencode_tools.py DB OUT [--since-ms MS]

Best effort by design: always exits 0, writing nothing if the store is absent or
unreadable.
"""

from __future__ import annotations

import json
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

#: Longest title / input summary kept per call.
SUMMARY_CHARS = 200


def _iso(ms: Any) -> str | None:
    if not isinstance(ms, (int, float)) or isinstance(ms, bool):
        return None
    stamp = datetime.fromtimestamp(ms / 1000.0, tz=timezone.utc)
    return stamp.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _clip(text: Any) -> str:
    text = "" if text is None else str(text)
    text = " ".join(text.split())
    return text if len(text) <= SUMMARY_CHARS else text[: SUMMARY_CHARS - 3] + "..."


def summarize_input(tool: str, data: Any) -> str:
    """Return a short, human-readable summary of a tool call's input."""
    if not isinstance(data, dict):
        return _clip(data)
    for key in ("command", "filePath", "file_path", "path", "pattern", "url", "description"):
        value = data.get(key)
        if value:
            if tool == "task" and data.get("subagent_type"):
                return _clip(f"[{data['subagent_type']}] {value}")
            return _clip(value)
    try:
        return _clip(json.dumps(data, sort_keys=True))
    except (TypeError, ValueError):
        return _clip(data)


def _connect(db: Path) -> sqlite3.Connection:
    try:
        return sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    except sqlite3.Error:
        return sqlite3.connect(str(db))


def extract(db: Path, since_ms: int | None = None) -> list[dict[str, Any]]:
    """Return one row per tool call in ``db``, oldest first.

    ``since_ms`` keeps only calls that started at or after that epoch time, so a
    resumed run (whose restored store still holds earlier segments' calls)
    reports only its own.
    """
    db = Path(db)
    if not db.is_file():
        return []
    conn = _connect(db)
    try:
        parents: dict[str, str | None] = {}
        try:
            for sid, parent in conn.execute("SELECT id, parent_id FROM session"):
                parents[str(sid)] = parent
        except sqlite3.Error:
            pass
        rows = conn.execute(
            "SELECT id, message_id, session_id, time_created, data FROM part "
            "ORDER BY time_created, id"
        ).fetchall()
    finally:
        conn.close()

    out: list[dict[str, Any]] = []
    for part_id, message_id, session_id, created, raw in rows:
        try:
            data = json.loads(raw)
        except (TypeError, ValueError):
            continue
        if not isinstance(data, dict) or data.get("type") != "tool":
            continue
        state = data.get("state") if isinstance(data.get("state"), dict) else {}
        times = state.get("time") if isinstance(state.get("time"), dict) else {}
        state_start, end = times.get("start"), times.get("end")
        # OpenCode 1.18 stamps state.time.start only milliseconds before end, so
        # it does not mark when the call began; the part is created when the
        # call is dispatched, which does.
        start = created if isinstance(created, (int, float)) else state_start
        if isinstance(state_start, (int, float)) and isinstance(start, (int, float)):
            start = min(start, state_start)
        anchor = start
        if since_ms is not None and isinstance(anchor, (int, float)) and anchor < since_ms:
            continue
        tool = str(data.get("tool", ""))
        duration = (
            round((end - start) / 1000.0, 3)
            if isinstance(start, (int, float)) and isinstance(end, (int, float))
            else None
        )
        parent = parents.get(str(session_id))
        metadata = state.get("metadata") if isinstance(state.get("metadata"), dict) else {}
        row: dict[str, Any] = {
            "part_id": part_id,
            "message_id": message_id,
            "session_id": session_id,
            "parent_session_id": parent,
            "subagent": parent is not None,
            "call_id": data.get("callID"),
            "tool": tool,
            "status": state.get("status"),
            "title": _clip(state.get("title")),
            "input": summarize_input(tool, state.get("input")),
            "start_ms": start,
            "end_ms": end,
            "started_at": _iso(start),
            "ended_at": _iso(end),
            "duration_seconds": duration,
        }
        if state.get("status") == "error":
            row["error"] = _clip(state.get("error"))
        if tool == "task" and metadata.get("sessionId"):
            row["child_session_id"] = metadata.get("sessionId")
        out.append(row)
    return out


def write(rows: list[dict[str, Any]], dest: Path) -> None:
    """Write ``rows`` as JSON lines to ``dest`` (atomically)."""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".tmp")
    with open(tmp, "w") as f:
        for row in rows:
            f.write(json.dumps(row, sort_keys=True) + "\n")
    tmp.replace(dest)


def main(argv: list[str]) -> int:
    try:
        args = list(argv)
        since: int | None = None
        if "--since-ms" in args:
            i = args.index("--since-ms")
            value = args[i + 1] if i + 1 < len(args) else ""
            del args[i : i + 2]
            since = int(value) if value.strip().isdigit() else None
        db, dest = Path(args[0]), Path(args[1])
        if db.is_file():
            write(extract(db, since), dest)
    except Exception as exc:  # noqa: BLE001 - never fail the run
        sys.stderr.write(f"opencode_tools: {type(exc).__name__}: {exc}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
