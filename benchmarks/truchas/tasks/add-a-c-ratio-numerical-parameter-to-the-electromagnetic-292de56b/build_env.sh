#!/bin/bash
# The image's prebuilt TPLs in /opt/truchas-tpl (Petaca 25.06, HYPRE 2.31, no
# Chaco) are too new for this Truchas tree. Overlay compatible versions in
# place so the standard configure/build/test helper scripts work unchanged.
set -euo pipefail
# Build the TPL overlay this (2024-era) Truchas tree needs on top of the
# image's prebuilt TPLs: Petaca 23.11, HYPRE 2.23.0 (both from the
# truchas-tpl repository history at /opt/src/truchas-tpl) and a static Chaco
# library compiled from the bundled SEACAS sources. Files go to $1/{lib,include}.
build_tpl_overlay() {
  local out=$1 base=$2 work jobs d f sub n
  local tplrepo=/opt/src/truchas-tpl
  local chaco_src=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  jobs=$(getconf _NPROCESSORS_ONLN)
  work=$(mktemp -d "${TMPDIR:-/tmp}/tpl-overlay.XXXXXX")
  mkdir -p "$out/lib" "$out/include"

  git -C "$tplrepo" cat-file blob 06d30815db1f72318fc49790f2d2f8fb24e0b39e > "$work/petaca.tgz"
  tar -C "$work" -xzf "$work/petaca.tgz"
  cmake -S "$work/petaca-23.11" -B "$work/petaca-build" -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D CMAKE_Fortran_COMPILER=gfortran-11 -D CMAKE_C_COMPILER=gcc-11 \
    -D YAJL_INCLUDE_DIR="$base/include" -D YAJL_LIBRARY="$base/lib/libyajl.so" \
    -D CMAKE_INSTALL_PREFIX="$work/petaca-inst" -D BUILD_SHARED_LIBS=ON \
    -D ENABLE_STD_MOD_PROC_NAME=ON -D ENABLE_TESTS=OFF -D ENABLE_EXAMPLES=OFF > "$work/petaca.log" 2>&1
  cmake --build "$work/petaca-build" --parallel "$jobs" --target install >> "$work/petaca.log" 2>&1
  cp -a "$work"/petaca-inst/lib/* "$out/lib/"

  git -C "$tplrepo" cat-file blob 45c5c7b1ceee14a5a7c6636f101264ad64f9e03f > "$work/hypre.tgz"
  tar -C "$work" -xzf "$work/hypre.tgz"
  cmake -S "$work/hypre-2.23.0/src" -B "$work/hypre-build" -G Ninja \
    -D CMAKE_BUILD_TYPE=Release -D BUILD_SHARED_LIBS=ON -D HYPRE_ENABLE_SHARED=ON \
    -D CMAKE_C_COMPILER=gcc-11 -D CMAKE_INSTALL_PREFIX="$work/hypre-inst" \
    -D HYPRE_WITH_MPI=ON -D HYPRE_ENABLE_FEI=OFF > "$work/hypre.log" 2>&1
  cmake --build "$work/hypre-build" --parallel "$jobs" --target install >> "$work/hypre.log" 2>&1
  cp -a "$work"/hypre-inst/lib/libHYPRE.so* "$out/lib/"
  cp -a "$work"/hypre-inst/include/* "$out/include/"

  mkdir -p "$work/chaco"
  for sub in "$chaco_src"/*/; do
    [[ -f $sub/CMakeLists.txt ]] || continue
    tr -s ' \t\n' ' ' < "$sub/CMakeLists.txt" | grep -o 'add_sources(chaco[^)]*)' \
      | sed 's/add_sources(chaco//;s/)//' | tr ' ' '\n' | grep '\.c$' | sed "s|^|$sub|" || true
  done > "$work/chaco_srcs.txt"
  n=0
  while read -r f; do n=$((n+1)); echo "$f $work/chaco/$n.o"; done < "$work/chaco_srcs.txt" \
    | xargs -P "$jobs" -n 2 sh -c 'gcc-11 -O2 -fPIC -w -I'"$chaco_src"'/main -I'"$chaco_src"'/util -c "$0" -o "$1"'
  ar rcs "$out/lib/libchaco.a" "$work"/chaco/*.o
  rm -rf "$work"
}

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
MARK=$TPL/.abc-runner-compat-tpl
if [[ -f $MARK ]]; then
  echo "TPL overlay already applied: $TPL"
  exit 0
fi
OV=$(mktemp -d "${TMPDIR:-/tmp}/tpl-ov.XXXXXX")
build_tpl_overlay "$OV" "$TPL"
rm -f "$TPL"/lib/libHYPRE.so*
for f in "$OV"/lib/* "$OV"/include/*; do
  rel=${f#"$OV"/}
  rm -rf "$TPL/$rel"
  cp -a "$f" "$TPL/$rel"
done
rm -rf "$OV"
touch "$MARK"
echo "TPL overlay applied: $TPL"
