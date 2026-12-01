#!/bin/bash
# Environment setup for this task. The image already has compilers, MPI and the
# TPL stack. This 2018 Truchas tree cannot be configured by
# /opt/truchas-tools/configure-truchas.sh (it has no config/linux-gcc.cmake and
# predates the installed HDF5/Exodus/HYPRE/petaca), so install helper scripts
# that build and run it the same way the grader does. Nothing in the workspace is modified.
set -euo pipefail
D=/tmp/truchas-legacy-tools
mkdir -p "$D"
cat > "$D/build-legacy-truchas.sh" <<'BUILD_EOF'
#!/bin/bash
# Build the Truchas executable from a source tree, applying the same compatibility
# shims the grader uses (this 2018 tree predates the image's TPL stack / compiler).
# Usage: build-legacy-truchas.sh [SOURCE_DIR]   (default: /workspace or /workspace/truchas)
# Prints the path of the built executable on the last line.
set -uo pipefail
S="${1:-}"
if [ -z "$S" ]; then
  if [ -f /workspace/CMakeLists.txt ] && [ -d /workspace/src/truchas ]; then S=/workspace; else S=/workspace/truchas; fi
fi
[ -d "$S/src/truchas" ] || { echo "not a Truchas tree: $S" >&2; exit 1; }
W=${TRUCHAS_LEGACY_DIR:-/tmp/truchas-legacy}
mkdir -p "$W/src" "$W/build" "$W/fake"
# ---- compatibility layer: lets this 2018 Truchas tree build/run against the image's newer TPLs ----
compat_setup_tools() {
  # $1 = scratch dir for fake tool shims
  local F="$1"
  mkdir -p "$F/bin" "$F/inc" "$F/lib" "$F/exinc"
  printf '#!/bin/sh\necho "SWIG Version 2.0.12"\n' > "$F/bin/swig"
  ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$F/lib/libhdf5.so"
  ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$F/lib/libhdf5_hl.so"
  cat > "$F/bin/h5pcc" <<H5
#!/bin/sh
if [ "\$1" = "-show" ]; then shift; echo "mpicc -I/opt/truchas-tpl/include -L$F/lib -L/opt/truchas-tpl/lib -lhdf5_hl -lhdf5 -lm -ldl \$*"; exit 0; fi
exec mpicc -I/opt/truchas-tpl/include "\$@" -L$F/lib -L/opt/truchas-tpl/lib -lhdf5_hl -lhdf5 -lm -ldl
H5
  chmod +x "$F/bin/swig" "$F/bin/h5pcc"
  sed 's/^#define EX_API_VERS_NODOT .*/#define EX_API_VERS_NODOT 825/' /opt/truchas-tpl/include/exodusII.h > "$F/exinc/exodusII.h"
}

compat_patch_tree() {
  # $1 = copy of the source tree (modified in place)
  local S="$1" D T M TM HX F
  D=$S/src/packages/danu/src
  T=$S/src/truchas
  sed -i 's/^hid_t danu_link_create_/herr_t danu_link_create_/' $D/link.c
  sed -i 's/^ *hid_t danu_data_read_int(/herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings/herr_t danu_data_read_strings/' $D/dataset.c
  sed -i 's/^hid_t mesh_create_coordinates(/herr_t mesh_create_coordinates(/; s/^herr_t mesh_create_connectivity(/hid_t mesh_create_connectivity(/' $D/mesh.c
  sed -i "s/call params%get('cmu', this%cmu, 0.05_r8)/call params%get('cmu', this%cmu, default=0.05_r8)/; s/call params%get('ke fraction', this%ke_fraction, 0.1_r8)/call params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" $T/flow/algebraic_turb_model_type.F90
  M=$T/distributed_mesh/mesh_manager.F90
  if ! grep -q "am_box" $M; then
    perl -0pi -e 's/(    type\(simpl_mesh\), pointer :: smesh\n)/$1    type(any_mesh) :: am_box\n/; s/call plist%set \(\x27mesh\x27, any_mesh\(smesh\)\)/am_box%mesh => smesh; call plist%set (\x27mesh\x27, am_box)/; s/call plist%set \(\x27mesh\x27, any_mesh\(umesh\)\)/am_box%mesh => umesh; call plist%set (\x27mesh\x27, am_box)/' $M
  fi
  TM=$T/flow/turbulence_models.F90
  if ! grep -q "terrmsg" $TM; then
    perl -0pi -e 's/(    logical ::off_\n)/$1    character(:), allocatable :: terrmsg\n/; s/call pp%get\(\x27type\x27, model, stat=stat\)/call pp%get(\x27type\x27, model, stat=stat, errmsg=terrmsg)/' $TM
  fi
  HX=$T/solver/hypre_ext.c
  if ! grep -q "HYPRE_Initialized" $HX; then
    perl -0pi -e 's/(HYPRE_Ext_IJMatrixCreate\(int ilower, int iupper, int jlower, int jupper, HYPRE_IJMatrix \*matrix\)\n\{\n  int ierr;\n)/$1  if (!HYPRE_Initialized()) HYPRE_Init();\n/; s/(HYPRE_Ext_IJVectorCreate\(int jlower, int jupper, HYPRE_IJVector \*vector\)\n\{\n  int ierr;\n)/$1  if (!HYPRE_Initialized()) HYPRE_Init();\n/' $HX
  fi
  # gfortran-11 miscompiles intrinsic assignment of arrays of boxes with polymorphic
  # allocatable components (shallow copy -> double free). Rewrite the common
  # "grow a box array" idioms into explicit deep copies.
  for F in $(grep -rl --include=*.F90 "%farray" $T); do
    perl -0pi -e 's/^([ \t]*)([\w%]+%farray)\(:size\((\w+)\)\)[ \t]*=[ \t]*\3[ \t]*$/$1block\n$1  integer :: cmpt_i\n$1  do cmpt_i = 1, size($3)\n$1    if (allocated($2(cmpt_i)%f)) deallocate($2(cmpt_i)%f)\n$1    if (allocated($3(cmpt_i)%f)) allocate($2(cmpt_i)%f, source=$3(cmpt_i)%f)\n$1  end do\n$1end block/mg; s/^([ \t]*)([\w%]+%farray\([^()\n]*(?:\([^()\n]*\))?[^()\n]*\))%f[ \t]*=[ \t]*(\w+)[ \t]*$/$1if (allocated($2%f)) deallocate($2%f)\n$1allocate($2%f, source=$3)/mg' $F
  done
}

compat_configure() {
  # $1 = patched source copy, $2 = build dir, $3 = fake tools dir
  local S="$1" B="$2" F="$3" PRE=()
  [ -f "$S/config/gcc-opt.cmake" ] && PRE=(-C "$S/config/gcc-opt.cmake")
  cmake -S "$S" -B "$B" -G "Unix Makefiles" "${PRE[@]}" -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release -DTRUCHAS_TPL_DIR=/opt/truchas-tpl -DCMAKE_PREFIX_PATH=/opt/truchas-tpl \
    -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_CXX_COMPILER=g++-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
    -DPYTHON_INCLUDE_DIR="$F/inc" -DPYTHON_LIBRARY=/usr/lib/x86_64-linux-gnu/libpython3.10.so.1 \
    -DNUMPY_INCLUDE_DIRS=/usr/lib/python3/dist-packages/numpy/core/include -DNUMPY_VERSION=1.21.5 \
    -DSWIG_DIR="$F" -DSWIG_VERSION=2.0.12 -DSWIG_EXECUTABLE="$F/bin/swig" \
    -DHDF5_C_COMPILER_EXECUTABLE="$F/bin/h5pcc" -DHDF5_IS_PARALLEL=ON \
    -DEXODUS_LIBRARY=/opt/truchas-tpl/lib/libexodus.so -DEXODUS_INCLUDE_DIR="$F/exinc" \
    "-DCMAKE_Fortran_FLAGS=-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -std=legacy" \
    -DCMAKE_C_FLAGS=-DH5_USE_18_API
}
# ---- end compatibility layer ----

rsync -a --delete --exclude=.git --exclude=/install --exclude=/build "$S/" "$W/src/"
compat_setup_tools "$W/fake"
compat_patch_tree "$W/src"
if [ ! -f "$W/build/CMakeCache.txt" ]; then
  compat_configure "$W/src" "$W/build" "$W/fake" > "$W/configure.log" 2>&1 || { tail -40 "$W/configure.log"; echo "configure failed" >&2; exit 1; }
fi
( cd "$W/build" && make -j"$(getconf _NPROCESSORS_ONLN)" truchas_exe ) > "$W/build.log" 2>&1 || { grep -B5 -A5 -E "Error|error:" "$W/build.log" | head -80; echo "build failed (see $W/build.log)" >&2; exit 1; }
for c in "$W"/build/src/truchas/t-*; do [ -f "$c" ] && [ -x "$c" ] && BIN="$c"; done
echo "$BIN"
BUILD_EOF
cat > "$D/run-legacy-truchas.sh" <<'RUN_EOF'
#!/bin/bash
# Usage: run-legacy-truchas.sh NPROCS INPUT.inp   (run from the directory holding the deck and mesh)
set -euo pipefail
N=$1; shift
W=${TRUCHAS_LEGACY_DIR:-/tmp/truchas-legacy}
BIN=$(ls "$W"/build/src/truchas/t-* 2>/dev/null | head -1)
[ -x "$BIN" ] || { echo "build first with build-legacy-truchas.sh" >&2; exit 1; }
export OMPI_MCA_rmaps_base_oversubscribe=1 OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
exec mpirun -np "$N" "$BIN" "$@"
RUN_EOF
chmod +x "$D/build-legacy-truchas.sh" "$D/run-legacy-truchas.sh"
echo "installed $D/build-legacy-truchas.sh and $D/run-legacy-truchas.sh"
