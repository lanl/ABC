#!/bin/bash
# Prepare the container so that the standard Truchas helper scripts
# (/opt/truchas-tools/{configure,build,test}-truchas.sh) can configure, build
# and run this (2021-era) Truchas tree against the prebuilt third-party
# library stack in $TRUCHAS_TPL_DIR (default /opt/truchas-tpl).
#
# The prebuilt TPL stack is newer than this source tree expects.  This script
# applies small, idempotent compatibility fixes to the TPL prefix in place:
#   * HDF5 1.14 accepted for a ">= 1.10.6" request (CMake config version file)
#   * Exodus: numeric EX_API_VERS_NODOT and the legacy libexoIIv2c name
#   * Chaco: static library providing the classic interface() entry point
#   * Petaca: rebuilt with legacy parameter_list API aliases, without the
#     GNU_PR93762 workaround (crashes with optional errmsg), and calling
#     HYPRE_Initialize() at load time (required by HYPRE >= 2.29)
# No Truchas source file is modified.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
MARK="$TPL/.truchas-compat-applied"
if [[ -f $MARK ]]; then
  echo "TPL compatibility fixes already applied in $TPL"
  exit 0
fi

CHACO=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
PETTAR=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz | head -1)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/tplcompat.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
BK="$TPL/.orig-before-compat"
mkdir -p "$BK"

# HDF5 config version
[[ -f $BK/hdf5-config-version.cmake ]] || cp "$TPL/cmake/hdf5-config-version.cmake" "$BK/"
printf 'set(PACKAGE_VERSION "1.14.4")\nset(PACKAGE_VERSION_COMPATIBLE TRUE)\n' > "$TPL/cmake/hdf5-config-version.cmake"

# Exodus
[[ -f $BK/exodusII.h ]] || cp "$TPL/include/exodusII.h" "$BK/"
sed -i -E 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' "$TPL/include/exodusII.h"
ln -sf libexodus.so "$TPL/lib/libexoIIv2c.so"

# Chaco
W="$WORK/chaco"; cp -r "$CHACO" "$W"
sed -i 's/^int    FREE_GRAPH                = TRUE;/int    FREE_GRAPH                = FALSE;/' "$W/main/user_params.c"
sed -i 's/^#define INTER_FACE interface$/#define INTER_FACE chaco_interface_int/' "$W/main/chaco.h"
cat > "$W/main/short_wrap.c" <<'EOC'
#include <stdlib.h>
#include "chaco.h"
int interface(int nvtxs, int *start, int *adjacency, int *vwgts, float *ewgts,
              float *x, float *y, float *z, char *outassignname, char *outfilename,
              short *assignment, int architecture, int ndims_tot, int mesh_dims[3],
              double *goal, int global_method, int local_method, int rqi_flag,
              int vmax, int ndims, double eigtol, long seed)
{
  int i, ierr;
  int *a = (int *) malloc((nvtxs > 0 ? nvtxs : 1) * sizeof(int));
  ierr = chaco_interface_int(nvtxs, start, adjacency, vwgts, ewgts, x, y, z,
      outassignname, outfilename, a, architecture, ndims_tot, mesh_dims, goal,
      global_method, local_method, rqi_flag, vmax, ndims, eigtol, seed);
  for (i = 0; i < nvtxs; i++) assignment[i] = (short) a[i];
  free(a);
  return ierr;
}
EOC
mkdir -p "$WORK/chacoobj"
( cd "$WORK/chacoobj" && gcc -O2 -fPIC -w -I"$W/main" -I"$W/util" -c $(find "$W" -name '*.c' ! -name main.c) \
  && rm -f "$TPL/lib/libchaco.a" && ar rcs "$TPL/lib/libchaco.a" ./*.o )

# Petaca
mkdir -p "$WORK/pet"
tar xzf "$PETTAR" -C "$WORK/pet"
P=$(ls -d "$WORK"/pet/petaca-*)
sed -i 's/^\(  \$<\$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>\)/#\1/' "$P/CMakeLists.txt"
python3 - "$P/src/parameter_list_type.F90" <<'EOP'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("    procedure :: set_path\n", "    procedure :: set_path\n    procedure :: name => path\n    procedure :: set_name => set_path\n", 1)
s = s.replace("        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64\n    procedure, private ::",
              "        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64, get_scalar_real64_legacy\n    procedure, private :: get_scalar_real64_legacy\n    procedure, private ::", 1)
leg = '''
  subroutine get_scalar_real64_legacy(this, name, value, dflt)
    class(parameter_list), intent(inout) :: this
    character(*), intent(in) :: name
    real(real64), intent(out) :: value
    real(real64), intent(in) :: dflt
    call this%get(name, value, default=dflt)
  end subroutine get_scalar_real64_legacy

  recursive subroutine get_scalar_real64('''
s = s.replace("\n  recursive subroutine get_scalar_real64(", leg, 1)
open(p, 'w').write(s)
EOP
printf '#include "HYPRE_utilities.h"\n__attribute__((constructor)) static void petaca_compat_hypre_init(void){ if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n' > "$P/src/hypre_init_compat.c"
sed -i 's/^    timer_tree_type.F90$/    timer_tree_type.F90\n    hypre_init_compat.c/' "$P/src/CMakeLists.txt"
sed -i "s|^target_link_libraries(petaca PUBLIC YAJL::YAJL dl)|find_package(MPI REQUIRED COMPONENTS C)\ntarget_link_libraries(petaca PUBLIC YAJL::YAJL dl $TPL/lib/libHYPRE.so MPI::MPI_C)\ntarget_include_directories(petaca PRIVATE $TPL/include)|" "$P/src/CMakeLists.txt"
cmake -S "$P" -B "$WORK/petb" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_PREFIX_PATH="$TPL" -DCMAKE_BUILD_RPATH="$TPL/lib" >/dev/null
cmake --build "$WORK/petb" --target petaca >/dev/null
if [[ ! -d $BK/petaca ]]; then
  mkdir -p "$BK/petaca"
  cp -P "$TPL"/lib/libpetaca.so "$TPL"/lib/*.mod "$BK/petaca/"
fi
rm -f "$TPL/lib/libpetaca.so"
cp "$WORK/petb/src/libpetaca.so" "$TPL/lib/"
cp "$WORK"/petb/src/mod_files/*.mod "$TPL/lib/"

touch "$MARK"
echo "TPL compatibility fixes applied in $TPL"
