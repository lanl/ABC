#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "usage: $0 [Debug|Release|RelWithDebInfo|MinSizeRel]" >&2
    exit 2
}

(( $# <= 1 )) || usage
build_type=${1:-Debug}
case $build_type in
    Debug|Release|RelWithDebInfo|MinSizeRel) ;;
    *) usage ;;
esac

# Defaults live OUTSIDE /workspace: under abc-runner the task workspace/ is
# bind-mounted onto /workspace, hiding the image's /workspace/build and
# /workspace/install. The dev workflow overrides these via TRUCHAS_* env vars
# (or bind-mounts at /workspace/build), so keeping /tmp defaults here is safe
# for both paths.
source_dir=${TRUCHAS_SOURCE_DIR:-/workspace/truchas}
build_dir=${TRUCHAS_BUILD_DIR:-/tmp/truchas-build}
install_dir=${TRUCHAS_INSTALL_DIR:-/tmp/truchas-install}
tpl_dir=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
config=$source_dir/config/linux-gcc.cmake

[[ -f $source_dir/CMakeLists.txt ]] || { echo "not a Truchas checkout: $source_dir" >&2; exit 1; }
[[ -f $config ]] || { echo "missing compiler config: $config" >&2; exit 1; }
[[ -d $tpl_dir ]] || { echo "TPL prefix not found: $tpl_dir" >&2; exit 1; }
mkdir -p "$build_dir" "$install_dir"

cmake -S "$source_dir" -B "$build_dir" -G Ninja \
    -C "$config" \
    -D CMAKE_BUILD_TYPE="$build_type" \
    -D CMAKE_INSTALL_PREFIX="$install_dir" \
    -D CMAKE_PREFIX_PATH="$tpl_dir" \
    -D TRUCHAS_TPL_DIR="$tpl_dir" \
    -D CMAKE_C_COMPILER=gcc-11 \
    -D CMAKE_CXX_COMPILER=g++-11 \
    -D CMAKE_Fortran_COMPILER=gfortran-11 \
    -D CMAKE_C_COMPILER_LAUNCHER=ccache \
    -D CMAKE_CXX_COMPILER_LAUNCHER=ccache \
    -D CMAKE_Fortran_COMPILER_LAUNCHER=ccache \
    -D BLA_VENDOR=Generic \
    -D USE_MUMPS=OFF \
    -D USE_PORTAGE=OFF \
    -D CMAKE_EXPORT_COMPILE_COMMANDS=ON
