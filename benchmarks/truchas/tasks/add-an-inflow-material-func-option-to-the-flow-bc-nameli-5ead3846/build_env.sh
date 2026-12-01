#!/bin/bash
# Make the prebuilt TPL stack in /opt/truchas-tpl usable by this (2023-era) Truchas tree:
#  * add the Chaco library (built from the SEACAS sources shipped in the image),
#  * rebuild petaca with the older parameter_list API this tree expects
#    (parameter_list%name()/%set_name(), and `default` as the 3rd positional get() argument),
#  * relink libHYPRE.so with a constructor that calls HYPRE_Initialize()
#    (hypre 2.31 requires it; this tree predates that requirement).
# Idempotent: does nothing if the marker file is present.
set -euo pipefail

compat_tpl() {
  local dest=$1
  local work
  [[ -f $dest/.truchas-compat-2023 ]] && return 0
  work=$(mktemp -d "${TMPDIR:-/tmp}/tplcompat.XXXXXX")
  local chaco_src=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  local petaca_src=/opt/build/truchas-tpl/petaca/src/petaca
  local hypre_bld=/opt/build/truchas-tpl/hypre/src/hypre-build
  if [[ $dest != /opt/truchas-tpl ]]; then
    mkdir -p "$dest"
    cp -a /opt/truchas-tpl/. "$dest/"
  fi

  # Chaco
  mkdir -p "$work/chaco"
  ( cd "$chaco_src" && find . -name '*.c' ! -path ./main/main.c | sed 's|^\./||' | \
      xargs -P "$(getconf _NPROCESSORS_ONLN)" -I{} sh -c \
      'gcc-11 -O2 -fPIC -w -Imain -Iutil -c {} -o '"$work"'/chaco/$(echo {} | tr / _).o' )
  rm -f "$dest/lib/libchaco.a"
  ar rcs "$dest/lib/libchaco.a" "$work"/chaco/*.o

  # petaca with legacy API
  cp -r "$petaca_src" "$work/petaca"
  python3 - "$work/petaca/src/parameter_list_type.F90" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("    procedure :: path\n    procedure :: set_path\n",
              "    procedure :: path\n    procedure :: set_path\n    procedure :: name => path\n    procedure :: set_name => set_path\n", 1)
s = s.replace("(this, name, value, stat, errmsg, default)", "(this, name, value, default, stat, errmsg)")
open(p, "w").write(s)
PY
  cmake -S "$work/petaca" -B "$work/petaca-build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 -DBUILD_SHARED_LIBS=ON \
    -DBUILD_TESTING=OFF -DCMAKE_PREFIX_PATH="$dest" -DCMAKE_INSTALL_PREFIX="$work/petaca-inst" >/dev/null
  cmake --build "$work/petaca-build" --parallel >/dev/null
  cmake --install "$work/petaca-build" >/dev/null
  cp -f "$work"/petaca-inst/lib/* "$dest/lib/"

  # HYPRE with automatic HYPRE_Initialize()
  cat > "$work/hypre_init.c" <<'C'
#include "HYPRE_utilities.h"
__attribute__((constructor)) static void truchas_compat_hypre_init(void) { HYPRE_Initialize(); }
C
  gcc-11 -O2 -fPIC -I"$dest/include" -I/usr/lib/x86_64-linux-gnu/openmpi/include \
    -c "$work/hypre_init.c" -o "$work/hypre_init.o"
  local objs
  objs=$(grep '^build libHYPRE.so: ' "$hypre_bld/build.ninja" | sed 's/^build libHYPRE.so: C_SHARED_LIBRARY_LINKER__HYPRE_Release //; s/ |.*//')
  ( cd "$hypre_bld" && gcc-11 -shared -fPIC -O3 -Wl,-soname,libHYPRE.so -o "$work/libHYPRE.so" $objs \
      "$work/hypre_init.o" -Wl,-rpath,/usr/lib/x86_64-linux-gnu/openmpi/lib \
      /usr/lib/x86_64-linux-gnu/openmpi/lib/libmpi.so -lm )
  cp -f "$work/libHYPRE.so" "$dest/lib/libHYPRE.so"

  touch "$dest/.truchas-compat-2023"
  rm -rf "$work"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  compat_tpl /opt/truchas-tpl
  echo "TPL compatibility setup complete"
fi
