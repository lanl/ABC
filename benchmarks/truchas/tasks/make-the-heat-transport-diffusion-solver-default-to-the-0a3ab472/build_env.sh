#!/bin/bash
# Prepare a TPL compatibility overlay so this (2022-era) Truchas tree can be
# configured, built and run against the newer TPL stack in /opt/truchas-tpl.
# The overlay is written to /opt/truchas-compat-tpl; use it by setting
#   TRUCHAS_TPL_DIR=/opt/truchas-compat-tpl
set -euo pipefail
# --- compat TPL overlay builder (shared) ---
build_compat_tpl() {
  local C="$1" W
  local TPL=/opt/truchas-tpl SRCS=/opt/src/truchas-tpl/tarfiles
  [[ -f $C/.compat-ok-v1 ]] && return 0
  rm -rf "$C"; mkdir -p "$C/lib" "$C/include"
  W="$(mktemp -d "${TMPDIR:-/tmp}/compat-src.XXXXXX")"
  local d f b
  for d in bin cmake share; do ln -s "$TPL/$d" "$C/$d"; done
  for f in "$TPL"/lib/*; do ln -s "$f" "$C/lib/"; done
  for f in "$TPL"/include/*; do ln -s "$f" "$C/include/"; done
  ln -sf libtruchas-hdf5.so "$C/lib/libhdf5.so"
  ln -sf libtruchas-hdf5_hl.so "$C/lib/libhdf5_hl.so"
  ln -sf libexodus.so "$C/lib/libexoIIv2c.so"
  rm -f "$C/include/exodusII.h"
  sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$TPL/include/exodusII.h" > "$C/include/exodusII.h"
  # HYPRE_Init at load time (required by newer HYPRE)
  cat > "$W/hyctor.c" <<'EOT'
#include "HYPRE_utilities.h"
__attribute__((constructor)) static void truchas_compat_hypre_init(void){ HYPRE_Init(); }
EOT
  rm -f "$C/lib/libtruchas-compat-hyinit.so"
  mpicc -shared -fPIC -I"$TPL/include" "$W/hyctor.c" -o "$C/lib/libtruchas-compat-hyinit.so" \
    -L"$TPL/lib" -Wl,--no-as-needed -lHYPRE -Wl,-rpath,"$TPL/lib"
  # Chaco with the legacy (short assignment, no graph free) interface
  tar -C "$W" -xzf "$SRCS"/seacas-*.tar.gz --wildcards '*/packages/seacas/libraries/chaco'
  local CH; CH="$(echo "$W"/seacas-*/packages/seacas/libraries/chaco)"
  sed -i 's/^#define INTER_FACE interface$/#define INTER_FACE chaco_int_iface/' "$CH/main/chaco.h"
  sed -i 's/^int    FREE_GRAPH                = TRUE;/int    FREE_GRAPH                = FALSE;/' "$CH/main/user_params.c"
  cat > "$W/shortwrap.c" <<'EOT'
#include <stdlib.h>
extern int chaco_int_iface(int, int*, int*, int*, float*, float*, float*, float*, char*, char*, int*,
  int, int, int*, double*, int, int, int, int, int, double, long);
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts, float *x, float *y, float *z,
  char *oan, char *ofn, short *assignment, int arch, int ndt, int mesh_dims[3], double *goal,
  int gm, int lm, int rqi, int vmax, int ndims, double eigtol, long seed)
{
  int *a = malloc(sizeof(int)*(nvtxs > 0 ? nvtxs : 1));
  int r = chaco_int_iface(nvtxs, start, adjacency, vwgts, ewgts, x, y, z, oan, ofn, a, arch, ndt, mesh_dims, goal, gm, lm, rqi, vmax, ndims, eigtol, seed);
  for (int i = 0; i < nvtxs; i++) assignment[i] = (short)a[i];
  free(a);
  return r;
}
EOT
  rm -f "$C/lib/libchaco.so"
  ( cd "$CH" && gcc-11 -O2 -fPIC -shared -w -Imain -Iutil $(find . -name '*.c' ! -path './main/main.c') "$W/shortwrap.c" \
      -o "$C/lib/libchaco.so" -lm -Wl,--no-as-needed -L"$C/lib" -ltruchas-compat-hyinit -Wl,-rpath,"$C/lib" )
  # Petaca with the legacy parameter_list API (name(), positional default)
  tar -C "$W" -xzf "$SRCS"/petaca-*.tar.gz
  local PT; PT="$(echo "$W"/petaca-*)"
  sed -i -E 's/^(  (recursive )?subroutine get_[a-z_0-9]+\(this, name, value), stat, errmsg, default\)/\1, default, stat, errmsg)/' "$PT/src/parameter_list_type.F90"
  sed -i 's/^    procedure :: path$/    procedure :: path\n    procedure :: name => path\n    procedure :: set_name => set_path/' "$PT/src/parameter_list_type.F90"
  sed -i 's/  \$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>//' "$PT/CMakeLists.txt"
  cmake -S "$PT" -B "$PT/b" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DCMAKE_C_COMPILER=gcc-11 -DYAJL_ROOT="$TPL" -DCMAKE_PREFIX_PATH="$TPL" -DBUILD_TESTING=OFF >/dev/null
  cmake --build "$PT/b" --parallel "$(getconf _NPROCESSORS_ONLN)" >/dev/null
  rm -f "$C/lib/libpetaca.so"; cp "$PT/b/src/libpetaca.so" "$C/lib/"
  for f in "$PT"/b/src/mod_files/*.mod; do rm -f "$C/lib/$(basename "$f")"; cp "$f" "$C/lib/"; done
  rm -rf "$W"
  touch "$C/.compat-ok-v1"
}
# --- end compat builder ---

DEST=/opt/truchas-compat-tpl
if ! build_compat_tpl "$DEST" 2>/dev/null; then
  DEST=/tmp/truchas-compat-tpl
  build_compat_tpl "$DEST"
fi
echo "compat TPL overlay ready at $DEST"
