#!/usr/bin/env bash
set -euo pipefail

build_dir=${TRUCHAS_BUILD_DIR:-/tmp/truchas-build}
jobs=${BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}
[[ -f $build_dir/CMakeCache.txt ]] || {
    echo "configure the build first: $build_dir" >&2
    exit 1
}
cmake --build "$build_dir" --parallel "$jobs" "$@"
ccache --show-stats
