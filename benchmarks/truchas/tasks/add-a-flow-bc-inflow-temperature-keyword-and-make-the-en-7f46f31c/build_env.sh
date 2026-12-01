#!/bin/bash
# Installs a helper that builds this 2019-era Truchas tree with the container's
# newer toolchain/TPLs. It copies the tree to a scratch location, applies
# compatibility-only fixes there (the original tree is never modified), then
# configures and builds the truchas executable.
set -euo pipefail
DEST=/opt/truchas-compat
mkdir -p "$DEST" 2>/dev/null || { DEST="${HOME:-/tmp}/truchas-compat"; mkdir -p "$DEST"; }
cat > "$DEST/prepare-build.sh" <<'PREP_EOF'
#!/bin/bash
# Usage: prepare-build.sh SRC_TREE WORK_DIR
# Copies SRC_TREE to WORK_DIR/src, applies container-compatibility fixes
# (toolchain/TPL era mismatches only), configures into WORK_DIR/build and
# builds the truchas executable. Prints the executable path on the last line.
set -euo pipefail
SRC_IN="${1:?source tree}"
WORK="${2:?work dir}"
if [[ -f "$SRC_IN/CMakeLists.txt" && -d "$SRC_IN/src/truchas" ]]; then
  :
elif [[ -f "$SRC_IN/truchas/CMakeLists.txt" && -d "$SRC_IN/truchas/src/truchas" ]]; then
  SRC_IN="$SRC_IN/truchas"
else
  echo "cannot locate Truchas source under $SRC_IN" >&2; exit 1
fi
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
rsync -a --delete --exclude .git "$SRC_IN/" "$WORK/src/"
S="$WORK/src"

mkdir -p "$WORK/fake/bin" "$WORK/fake/include"
cat > "$WORK/fake/bin/swig" <<'EOS'
#!/bin/sh
echo ""
echo "SWIG Version 2.0.12"
EOS
chmod +x "$WORK/fake/bin/swig"

cat > "$S/config/linux-gcc.cmake" <<EOC
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz -w" CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR $WORK/fake/include CACHE PATH "")
set(SWIG_EXECUTABLE $WORK/fake/bin/swig CACHE FILEPATH "")
set(SWIG_DIR $WORK/fake CACHE PATH "")
set(SWIG_VERSION 2.0.12 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/lib/python3/dist-packages/numpy/core/include CACHE PATH "")
set(NUMPY_VERSION 1.21 CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_VERSION 825 CACHE STRING "")
EOC

python3 - "$S" <<'EOP'
import sys, os, re
S = sys.argv[1]
def sub(rel, a, b, count=0):
    p = os.path.join(S, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    if a in s:
        s = s.replace(a, b) if count == 0 else s.replace(a, b, count)
        open(p, 'w').write(s)
def rsub(rel, pat, rep):
    p = os.path.join(S, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    s2 = re.sub(pat, rep, s)
    if s2 != s:
        open(p, 'w').write(s2)
sub('cmake/Modules/FindNumPy.cmake', 'print numpy.get_include()', 'print(numpy.get_include())')
sub('cmake/Modules/FindNumPy.cmake', 'print numpy.__version__', 'print(numpy.__version__)')
sub('cmake/Modules/FindExodus.cmake', 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')
d = 'src/packages/danu/src/'
sub(d+'danu_dataset.h', 'herr_t danu_data_read_int(', 'hid_t danu_data_read_int(')
sub(d+'danu_dataset.h', 'herr_t danu_data_read_strings(', 'hid_t danu_data_read_strings(')
sub(d+'danu_dataset.h', 'herr_t danu_data_read_strings2(', 'hid_t danu_data_read_strings2(')
for f in ['soft', 'hard', 'external']:
    sub(d+'danu_link.h', 'herr_t danu_link_create_%s(' % f, 'hid_t danu_link_create_%s(' % f)
sub(d+'danu_mesh.h', 'herr_t mesh_create_coordinates(', 'hid_t mesh_create_coordinates(')
sub(d+'danu_mesh.h', 'hid_t  mesh_create_connectivity(', 'herr_t mesh_create_connectivity(')
sub(d+'h5_object.c', 'H5Oget_info_by_name(', 'H5Oget_info_by_name1(')
sub(d+'h5_object.c', 'H5O_info_t ', 'H5O_info1_t ')
rsub('src/truchas/flow/algebraic_turb_model_type.F90', r"(this%cmu,\s*)0\.05_r8\)", r"\1default=0.05_r8)")
rsub('src/truchas/flow/algebraic_turb_model_type.F90', r"(this%ke_fraction,\s*)0\.1_r8\)", r"\1default=0.1_r8)")
p = 'src/truchas/distributed_mesh/mesh_manager.F90'
for m in ['smesh', 'umesh']:
    sub(p, "call plist%%set ('mesh', any_mesh(%s))" % m,
        "block; type(any_mesh) :: am_; am_%%mesh => %s; call plist%%set ('mesh', am_); end block" % m)
sub('src/truchas/flow/turbulence_models.F90', "call pp%get('type', model, stat=stat)",
    "block; character(:), allocatable :: emsg_; call pp%get('type', model, stat=stat, errmsg=emsg_); end block")
sub('src/truchas/flow/flow_bc_factory_type.F90', "call plist%get(param, const, stat=stat)",
    "block; character(:), allocatable :: emsg_; call plist%get(param, const, stat=stat, errmsg=emsg_); end block")
sub('src/truchas/mesh_functions/bndry_face_func_type.F90',
"""    this%farray(:size(ftmp)) = ftmp
    this%farray(size(ftmp)+1)%f = f
""",
"""    block; integer :: jj_
    do jj_ = 1, size(ftmp)
      call move_alloc(ftmp(jj_)%f, this%farray(jj_)%f)
    end do
    end block
    allocate(this%farray(size(ftmp)+1)%f, source=f)
""")
rsub('src/truchas/utilities/integer_set_type.F90', r"elemental subroutine set_add \(this, value\)", "subroutine set_add (this, value)")
p = 'src/truchas/solver/hypre_ext.c'
pp = os.path.join(S, p)
if os.path.exists(pp):
    s = open(pp).read()
    if 'ext_hypre_init_' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n',
            '#include "_hypre_parcsr_ls.h"\n\nstatic void ext_hypre_init_(void) { if (!HYPRE_Initialized()) HYPRE_Init(); }\n', 1)
        s = s.replace('ierr = HYPRE_IJMatrixCreate(', 'ext_hypre_init_();\n  ierr = HYPRE_IJMatrixCreate(')
        s = s.replace('ierr = HYPRE_IJVectorCreate(', 'ext_hypre_init_();\n  ierr = HYPRE_IJVectorCreate(')
        open(pp, 'w').write(s)
EOP

export TRUCHAS_SOURCE_DIR="$S"
export TRUCHAS_BUILD_DIR="$WORK/build"
export TRUCHAS_INSTALL_DIR="$WORK/install"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || {
  tail -40 "$WORK/configure.log" >&2; echo "configure failed" >&2; exit 1; }
ok=0
for i in 1 2 3 4 5; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe -- -w dupbuild=warn -k 0 > "$WORK/build.log" 2>&1; then
    ok=1; break
  fi
done
if [[ $ok != 1 ]]; then
  grep -E "FAILED|Error|error:" -A6 "$WORK/build.log" | head -80 >&2
  echo "build failed" >&2; exit 1
fi
exe=""
for c in "$WORK"/build/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && exe="$c"
done
[[ -n $exe ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
PREP_EOF
chmod +x "$DEST/prepare-build.sh"
echo "installed $DEST/prepare-build.sh"
