"""Tests for the memory_cgroup cap (systemd user scopes).

The tests that create real scopes need a user systemd manager with the memory
controller delegated (as on many HPC compute nodes); they are skipped elsewhere.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from automaton import sandbox as sandbox_mod
from automaton.sandbox import MemoryCgroupUnavailable, Sandbox


def _scopes_available() -> bool:
    if shutil.which("systemd-run") is None:
        return False
    probe = subprocess.run(
        ["systemd-run", "--user", "--scope", "--quiet", "--property=MemoryMax=67108864", "--",
         "bash", "-c", "cat /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.max"],
        capture_output=True, text=True, check=False,
    )
    return probe.returncode == 0 and probe.stdout.strip() == "67108864"


needs_scopes = pytest.mark.skipif(not _scopes_available(), reason="no user systemd scope with MemoryMax")

ALLOC_400MB = [
    sys.executable, "-c",
    "import time\nb=[]\nfor _ in range(40):\n    b.append(bytearray(10*1024*1024)); time.sleep(0.01)\n",
]
MB = 1024 * 1024


@pytest.fixture(autouse=True)
def _reset_probe_cache():
    Sandbox._memory_cgroup_checked = False
    yield
    Sandbox._memory_cgroup_checked = False


@needs_scopes
def test_exceeding_the_cap_is_killed_and_counted(tmp_path: Path) -> None:
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)
    log = tmp_path / "run.log"

    result = sb._run_logged(ALLOC_400MB, log, memory_limit_bytes=150 * MB)

    assert result.returncode == 128 + 9
    assert sb.last_oom_kills >= 1
    text = log.read_text()
    assert "cgroup, all processes together" in text
    assert "Automaton memory cap exceeded" in text


@needs_scopes
def test_cap_bounds_the_total_not_each_process(tmp_path: Path) -> None:
    # Four 60 MB processes each fit under a 150 MB per-process ulimit, but not
    # together under a 150 MB total cap.
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)
    child = "import time; b=bytearray(60*1024*1024); b[::4096]=b'x'*len(b[::4096]); time.sleep(3)"
    cmd = ["bash", "-c", " & ".join([f"{sys.executable} -c \"{child}\""] * 4) + "; wait"]

    sb._run_logged(cmd, tmp_path / "run.log", memory_limit_bytes=150 * MB)

    assert sb.last_oom_kills >= 1


@needs_scopes
def test_staying_under_the_cap_reports_no_kills(tmp_path: Path) -> None:
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)

    result = sb._run_logged(ALLOC_400MB, tmp_path / "run.log", memory_limit_bytes=1024 * MB)

    assert result.returncode == 0
    assert sb.last_oom_kills == 0


@needs_scopes
def test_exit_code_passes_through(tmp_path: Path) -> None:
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)

    result = sb._run_logged(["bash", "-c", "exit 7"], tmp_path / "run.log", memory_limit_bytes=256 * MB)

    assert result.returncode == 7
    assert sb.last_oom_kills == 0


@needs_scopes
def test_background_leftovers_are_killed(tmp_path: Path) -> None:
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)
    marker = tmp_path / "leftover.pid"
    cmd = ["bash", "-c", f"setsid sleep 300 >/dev/null 2>&1 & echo $! > {marker}"]

    sb._run_logged(cmd, tmp_path / "run.log", memory_limit_bytes=256 * MB)
    pid = int(marker.read_text())
    for _ in range(50):
        if not Path(f"/proc/{pid}").exists():
            break
        time.sleep(0.1)

    assert not Path(f"/proc/{pid}").exists()


@needs_scopes
def test_no_cgroup_mode_keeps_ulimit(tmp_path: Path) -> None:
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=False)
    log = tmp_path / "run.log"

    result = sb._run_logged(["bash", "-c", "ulimit -v"], log, memory_limit_bytes=256 * MB)

    assert result.returncode == 0
    assert "ulimit -v, per process" in log.read_text()
    assert str(256 * 1024) in log.read_text()


def test_unavailable_scope_fails_loudly(tmp_path: Path, monkeypatch) -> None:
    real_run = subprocess.run

    def fake_run(cmd, *args, **kwargs):
        if cmd and cmd[0] == "systemd-run":
            return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="Failed to connect to bus")
        return real_run(cmd, *args, **kwargs)

    monkeypatch.setattr(sandbox_mod.subprocess, "run", fake_run)
    sb = Sandbox(host_root=tmp_path, stream_output=False, memory_cgroup=True)

    with pytest.raises(MemoryCgroupUnavailable, match="Failed to connect to bus"):
        sb._run_logged(["true"], tmp_path / "run.log", memory_limit_bytes=256 * MB)
    assert not (tmp_path / "run.log").exists()
