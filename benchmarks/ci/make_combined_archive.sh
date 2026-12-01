#!/usr/bin/env bash
# Package ALL expanded task groups into a single combined archive set.
#
#   ci/make_combined_archive.sh <expanded-root> <dist-dir> [name]
#
# Given <expanded-root>/ containing one or more expanded group dirs (each with
# its own group.yaml), as produced by running ci/expand.sh for every group into
# the same <expanded-root>, writes:
#   <dist-dir>/<name>.tar.gz   (gzip tarball; archive root contains the group dirs)
#   <dist-dir>/<name>.sqfs     (squashfs image whose root contains the group dirs)
#
# Both forms are consumed by a single `abc-runner install <archive>`, which
# installs every group found:
#   * install._iter_group_dirs treats a dir containing group dirs as multiple
#     groups (each child with a group.yaml) -- we tar the group dirs at the root.
#   * squashfs materialization likewise handles an image whose root contains
#     multiple group dirs (each with group.yaml).
#
# `name` defaults to "benchmarks".
set -euo pipefail

EXPANDED_ROOT="${1:?usage: ci/make_combined_archive.sh <expanded-root> <dist-dir> [name]}"
DIST_DIR="${2:?usage: ci/make_combined_archive.sh <expanded-root> <dist-dir> [name]}"
NAME="${3:-benchmarks}"

EXPANDED_ROOT="${EXPANDED_ROOT%/}"

# Collect the group dirs (direct children with a group.yaml).
# NB: do NOT name this array GROUPS -- that is a bash special variable (the
# caller's group IDs) and appending to it yields garbage numeric entries.
group_dirs=()
for d in "${EXPANDED_ROOT}"/*/; do
  [[ -f "${d}group.yaml" ]] || continue
  name="${d%/}"        # strip trailing slash
  name="${name##*/}"   # strip leading path -> basename, no subshell
  group_dirs+=("${name}")
done
if [[ ${#group_dirs[@]} -eq 0 ]]; then
  echo "no expanded task groups (dirs with group.yaml) found under ${EXPANDED_ROOT}" >&2
  exit 1
fi
echo "combining groups: ${group_dirs[*]}"

mkdir -p "${DIST_DIR}"
TARBALL="${DIST_DIR}/${NAME}.tar.gz"
IMAGE="${DIST_DIR}/${NAME}.sqfs"

# tar: archive root contains the group dirs (fortran_transpilation/, truchas/, ...).
tar czf "${TARBALL}" -C "${EXPANDED_ROOT}" "${group_dirs[@]}"

# squashfs: build an image whose root contains only the group dirs. mksquashfs
# takes multiple source dirs and places each at the image root by name.
rm -f "${IMAGE}"
srcs=()
for g in "${group_dirs[@]}"; do srcs+=("${EXPANDED_ROOT}/${g}"); done
mksquashfs "${srcs[@]}" "${IMAGE}" -noappend -no-progress >/dev/null

echo "ci/make_combined_archive.sh: wrote ${TARBALL} and ${IMAGE}"
