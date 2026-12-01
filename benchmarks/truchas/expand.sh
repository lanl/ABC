#!/usr/bin/env bash
# Expand the truchas task group into a fully abc-runner-loadable group directory.
#
#   truchas/expand.sh <outdir> [task-id ...]
#
# Produces <outdir>/truchas/ containing:
#   group.yaml, Dockerfile.jinja2, group_prompt.md
#   <task-id>/            (one per task in manifest.jsonl, or only those named)
#     prompt.md, build_env.sh, verification/verify_solution.sh
#     workspace/          (a git bundle-cutoff checkout at the task's parent_sha,
#                          carrying real history up to the cutoff and NOTHING
#                          after it -- see _expand.py)
#
# The committed source ships only the lightweight per-task material (prompt,
# build_env, verifier) plus manifest.jsonl (task_id + change sha + parent_sha)
# and truchas.bundle (the full Truchas history, tracked with git-LFS). This
# script rebuilds each heavy workspace deterministically from the cutoff. Every
# workspace is re-validated: expansion hard-fails unless HEAD == cutoff, git fsck
# passes, there is no remote, the object set is exactly the cutoff set, and the
# change commit is absent -- so future git history can never leak into a
# benchmark workspace.
#
# Requirements: git (>= 2.23 for `git switch`; older gits fall back to
# `checkout -b`), git-lfs (to have fetched the bundle), and Python >= 3.8 (no
# third-party packages). TRUCHAS_EXPAND_JOBS sets parallelism (default 4).
set -euo pipefail

GROUP_ID="truchas"
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OUT_ROOT="${1:?usage: expand.sh <outdir> [task-id ...]}"
shift

PYTHON="${PYTHON:-python3}"

BUNDLE="${SRC_DIR}/truchas.bundle"
if [[ ! -f "${BUNDLE}" ]]; then
  echo "truchas.bundle not found at ${BUNDLE}" >&2
  echo "It is tracked with git-LFS; run 'git lfs pull' first." >&2
  exit 1
fi
# Guard against an unfetched LFS pointer masquerading as the bundle.
if head -c 64 "${BUNDLE}" | grep -q "git-lfs.github.com/spec"; then
  echo "truchas.bundle is an unfetched git-LFS pointer; run 'git lfs pull'." >&2
  exit 1
fi

BENCHMARKS_TRUCHAS_SRC_DIR="${SRC_DIR}" \
  "${PYTHON}" "${SRC_DIR}/_expand.py" "${OUT_ROOT}" "$@"

echo "expanded ${GROUP_ID} -> ${OUT_ROOT}/${GROUP_ID}"
