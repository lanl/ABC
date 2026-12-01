#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "usage: $0 IMAGE TRUCHAS_SOURCE BUILD_ROOT [COMMAND [ARG...]]" >&2
    exit 2
}

(( $# >= 3 )) || usage
image=$1
source_dir=$2
build_root=$3
shift 3

export CH_IMAGE_STORAGE=${CH_IMAGE_STORAGE:-/var/tmp/${USER:?USER is not set}.truchas-ch}

[[ -d $source_dir ]] || { echo "source directory not found: $source_dir" >&2; exit 1; }
source_dir=$(cd "$source_dir" && pwd)
mkdir -p "$build_root" "$build_root/install" "$build_root/ccache"
build_root=$(cd "$build_root" && pwd)
tools_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[[ -e $image ]] && image=$(realpath "$image")

command=(/bin/bash)
(( $# == 0 )) || command=("$@")

exec ch-run \
    --bind "$source_dir:/workspace/truchas" \
    --bind "$build_root:/workspace/build" \
    --bind "$build_root/install:/workspace/install" \
    --bind "$build_root/ccache:/workspace/ccache" \
    --bind "$tools_dir:/workspace/tools" \
    --cd /workspace/truchas \
    --write-fake \
    "$image" -- "${command[@]}"
