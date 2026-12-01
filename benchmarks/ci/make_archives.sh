#!/usr/bin/env bash
# Package an expanded task group into abc-runner-installable archives.
#
#   ci/make_archives.sh <group> <expanded-root> <dist-dir>
#
# Given <expanded-root>/<group>/ (as produced by ci/expand.sh), writes:
#   <dist-dir>/<group>.tar.gz   (gzip tarball; archive root IS the group dir)
#   <dist-dir>/<group>.sqfs     (squashfs image of the group dir)
#
# Both forms are directly consumable by `abc-runner install`:
#   * install._iter_group_dirs accepts a group dir at the archive root OR a
#     parent dir containing groups -- we place the group dir at the tar root.
#   * squashfs._copy_group_root accepts group.yaml at the image root or one
#     level down -- we mksquashfs the group dir itself (group.yaml at root).
set -euo pipefail

GROUP="${1:?usage: ci/make_archives.sh <group> <expanded-root> <dist-dir>}"
EXPANDED_ROOT="${2:?usage: ci/make_archives.sh <group> <expanded-root> <dist-dir>}"
DIST_DIR="${3:?usage: ci/make_archives.sh <group> <expanded-root> <dist-dir>}"

GROUP_DIR="${EXPANDED_ROOT%/}/${GROUP}"
if [[ ! -f "${GROUP_DIR}/group.yaml" ]]; then
  echo "expanded group dir not found or invalid: ${GROUP_DIR} (missing group.yaml)" >&2
  exit 1
fi

mkdir -p "${DIST_DIR}"
TARBALL="${DIST_DIR}/${GROUP}.tar.gz"
IMAGE="${DIST_DIR}/${GROUP}.sqfs"

# tar: archive root is the group dir itself (so `abc-runner install <group>.tar.gz`
# sees group.yaml one level down under <group>/, which _iter_group_dirs handles).
tar czf "${TARBALL}" -C "${EXPANDED_ROOT}" "${GROUP}"

# squashfs: image contents ARE the group dir contents (group.yaml at the image
# root). -noappend so re-runs overwrite rather than append.
rm -f "${IMAGE}"
mksquashfs "${GROUP_DIR}" "${IMAGE}" -noappend -no-progress >/dev/null

echo "ci/make_archives.sh: wrote ${TARBALL} and ${IMAGE}"
