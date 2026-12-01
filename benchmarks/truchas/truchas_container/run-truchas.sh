#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "usage: $0 IMAGE BUILD_ROOT INPUT.inp [TRUCHAS_ARG...]" >&2
    exit 2
}

(( $# >= 3 )) || usage
image=$1
build_root=$2
input=$3
shift 3

export CH_IMAGE_STORAGE=${CH_IMAGE_STORAGE:-/var/tmp/${USER:?USER is not set}.truchas-ch}

[[ $input == *.inp ]] || { echo "input must end in .inp: $input" >&2; exit 2; }
[[ -f $input ]] || { echo "input not found: $input" >&2; exit 1; }
[[ -d $build_root ]] || { echo "build root not found: $build_root" >&2; exit 1; }
build_root=$(cd "$build_root" && pwd)
case_dir=$(cd "$(dirname "$input")" && pwd)
input_name=$(basename "$input")
[[ -e $image ]] && image=$(realpath "$image")

binary=$build_root/truchas/src/truchas/t-linux.x86_64.gnu
if [[ ! -x $binary ]]; then
    shopt -s nullglob
    candidates=("$build_root"/truchas/src/truchas/t-*)
    executables=()
    for candidate in "${candidates[@]}"; do
        [[ -f $candidate && -x $candidate ]] && executables+=("$candidate")
    done
    (( ${#executables[@]} == 1 )) || {
        echo "expected one Truchas executable under $build_root/truchas/src/truchas" >&2
        exit 1
    }
    binary=${executables[0]}
fi
container_binary=/workspace/build/truchas/src/truchas/$(basename "$binary")

exec ch-run \
    --bind "$build_root:/workspace/build" \
    --bind "$case_dir:/workspace/case" \
    --cd /workspace/case \
    --write-fake \
    "$image" -- "$container_binary" "$input_name" "$@"
