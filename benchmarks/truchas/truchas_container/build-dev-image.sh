#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "usage: $0 [IMAGE_TAG]" >&2
    exit 2
}

(( $# <= 1 )) || usage
recipe_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
image=${1:-truchas-dev:ubuntu22-gcc11-tpl-794c2fef7182}

command -v ch-image >/dev/null || { echo "ch-image is required" >&2; exit 1; }
command -v ch-checkns >/dev/null || { echo "ch-checkns is required" >&2; exit 1; }
command -v ch-run >/dev/null || { echo "ch-run is required" >&2; exit 1; }

ch-image --version
ch-checkns

export CH_IMAGE_STORAGE=${CH_IMAGE_STORAGE:-/var/tmp/${USER:?USER is not set}.truchas-ch}
[[ $CH_IMAGE_STORAGE == /* ]] || {
    echo "CH_IMAGE_STORAGE must be absolute: $CH_IMAGE_STORAGE" >&2
    exit 2
}
# Keep the build log OUTSIDE CH_IMAGE_STORAGE: ch-image treats a storage dir
# that already contains unexpected entries (e.g. a logs/ subdir) as invalid and
# refuses to initialize it. Let ch-image own CH_IMAGE_STORAGE exclusively.
log_dir=${TRUCHAS_BUILD_LOG_DIR:-/var/tmp/${USER:?USER is not set}.truchas-build-logs}
mkdir -p "$log_dir"
log="$log_dir/truchas-dev-$(date +%Y%m%dT%H%M%S).log"

# Charliecloud 0.44 does not accept repo@sha256 syntax in FROM. Pre-pull the
# amd64 base so FROM is a cache hit. NOTE: the ubuntu:22.04 tag is a moving
# target (Canonical re-publishes it for patches); we no longer pin its digest.
ch-image pull --arch=amd64 ubuntu:22.04

echo "Building $image with CH_IMAGE_STORAGE=$CH_IMAGE_STORAGE"
ch-image build -t "$image" -f "$recipe_dir/Dockerfile.dev" "$recipe_dir" \
    2>&1 | tee "$log"

echo "Running dependency smoke test"
ch-run "$image" -- /bin/bash -lc '
set -euo pipefail
gcc-11 --version
test "$(cmake --version | sed -n "1s/^cmake version //p")" = 3.30.5
ninja --version
mpicc --showme
mpifort --showme
ompi_info --version
ccache --version
gdb --version
python3 -c "import h5py, numpy; print(h5py.version.info); print(numpy.__version__)"
test "$(find /opt/truchas-tpl -maxdepth 2 -type f -print -quit)"
'
echo "Built $image; log: $log"
