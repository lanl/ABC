#!/usr/bin/env bash
set -euo pipefail

build_dir=${TRUCHAS_BUILD_DIR:-/tmp/truchas-build}
jobs=${TEST_JOBS:-$(getconf _NPROCESSORS_ONLN)}
[[ -f $build_dir/CTestTestfile.cmake ]] || {
    echo "configured test tree not found: $build_dir" >&2
    exit 1
}
ctest --test-dir "$build_dir" --output-on-failure --parallel "$jobs" "$@"
