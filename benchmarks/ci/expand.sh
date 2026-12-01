#!/usr/bin/env bash
# Expand a single task group into a fully abc-runner-loadable group directory.
#
#   ci/expand.sh <group> <outdir> [group-specific args...]
#
# Dispatches to the group's own <group>/expand.sh, which emits
# <outdir>/<group>/ (group.yaml + Dockerfile.jinja2 + optional group_prompt.md +
# per-task dirs). That expanded tree is exactly what `abc-runner install`
# consumes and what ci/make_archives.sh packages. Extra arguments are passed to
# the group's expand.sh (truchas accepts a list of task ids to expand).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

GROUP="${1:?usage: ci/expand.sh <group> <outdir> [args...]}"
OUT_ROOT="${2:?usage: ci/expand.sh <group> <outdir> [args...]}"
shift 2

GROUP_EXPAND="${REPO_ROOT}/${GROUP}/expand.sh"
if [[ ! -x "${GROUP_EXPAND}" && ! -f "${GROUP_EXPAND}" ]]; then
  echo "no expand.sh for group '${GROUP}' (looked for ${GROUP_EXPAND})" >&2
  exit 1
fi

mkdir -p "${OUT_ROOT}"
bash "${GROUP_EXPAND}" "${OUT_ROOT}" "$@"

echo "ci/expand.sh: ${GROUP} expanded under ${OUT_ROOT}/${GROUP}"
