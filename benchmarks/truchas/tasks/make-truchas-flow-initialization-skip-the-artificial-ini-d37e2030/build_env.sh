#!/bin/bash
# Environment setup. The image already provides compilers, MPI and the TPLs.
# This only installs an optional helper script, truchas-compat-build.sh, that
# builds a shimmed private copy of the 2019-era source tree against the
# image's newer toolchain.
set -euo pipefail
DEST=/opt/truchas-tools
[[ -w $DEST ]] || DEST=/usr/local/bin
cat > "$DEST/truchas-compat-build.sh" <<'HELPER_EOF'
#!/bin/bash
# truchas-compat-build.sh [SOURCE_TREE] [SCRATCH_DIR]
# Builds a private COPY of this (2019-era) Truchas tree against the image's
# newer toolchain (gfortran-11, HYPRE 2.31, petaca 25.06), applying small
# compatibility shims to the copy only; your tree is never modified.
set -euo pipefail
SRC="$(cd "${1:-/workspace}" && pwd)"
if [[ -f "$SRC/truchas/CMakeLists.txt" && ! -f "$SRC/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
SCRATCH="${2:-/tmp/truchas-compat}"
mkdir -p "$SCRATCH"; SCRATCH="$(cd "$SCRATCH" && pwd)"; rm -rf "$SCRATCH/src"
fail() { echo "truchas-compat-build: $*" >&2; exit 1; }
[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "no Truchas source tree at $SRC"
# ---------------------------------------------------------------------------
# 1. Private copy of the tree + toolchain-compatibility shims (the 2019 tree
#    predates the gfortran-11 / HYPRE-2.31 / petaca-25 stack in this image).
#    None of these shims touch the flow code.
# ---------------------------------------------------------------------------
TREE="$SCRATCH/src"
mkdir -p "$TREE"
rsync -a --exclude='.git' --exclude='/build*' --exclude='/install*' "$SRC/" "$TREE/" \
  || fail "could not copy source tree"

python3 - "$TREE" <<'PYEOF' || exit 1
import os, re, sys
root = sys.argv[1]
def edit(rel, pairs, required=False):
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        if required: raise SystemExit("missing " + rel)
        return
    s = open(p).read(); o = s
    for a, b in pairs:
        if a in s: s = s.replace(a, b)
    if s != o: open(p, 'w').write(s)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
with open(cfg, 'w') as f:
    f.write('set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")\n'
            'set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch" CACHE STRING "")\n'
            'set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")\n'
            'set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")\n'
            'set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")\n')

edit('cmake/Modules/FindExodus.cmake',
     [('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')])
edit('src/truchas/utilities/integer_set_type.F90',
     [('procedure, private :: set_add_array', 'procedure :: set_add_array')])
edit('src/truchas/materials/matl_mesh_func_type.F90',
     [('call first%mset%add(matids)', 'call first%mset%set_add_array(matids)'),
      ('call set%add(this%reg(n)%mlist)', 'call set%set_add_array(this%reg(n)%mlist)')])
edit('src/truchas/flow/algebraic_turb_model_type.F90',
     [("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)"),
      ("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)")])
mm = 'src/truchas/distributed_mesh/mesh_manager.F90'
p = os.path.join(root, mm)
if os.path.exists(p):
    s = open(p).read()
    if "any_mesh(smesh)" in s or "any_mesh(umesh)" in s or "any_mesh())" in s:
        s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "lanl_box%mesh => smesh; call plist%set ('mesh', lanl_box)")
        s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "lanl_box%mesh => umesh; call plist%set ('mesh', lanl_box)")
        s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', lanl_box0)")
        s = s.replace("    type(simpl_mesh), pointer :: smesh\n",
                      "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: lanl_box\n", 1)
        s = re.sub(r"(subroutine read_truchas_mesh_namelists \(lun\).*?type\(parameter_list\), pointer :: plist\n)",
                   lambda m: m.group(1) + "    type(any_mesh) :: lanl_box0\n", s, count=1, flags=re.S)
        open(p, 'w').write(s)
hx = os.path.join(root, 'src/truchas/solver/hypre_ext.c')
if os.path.exists(hx):
    s = open(hx).read()
    if 'lanl_hypre_init' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n',
                      '#include "_hypre_parcsr_ls.h"\n\nstatic void lanl_hypre_init(void) { if (!HYPRE_Initialized()) HYPRE_Initialize(); }\n', 1)
        s = s.replace("{\n  int ierr;\n  ierr = HYPRE_IJMatrixCreate",
                      "{\n  int ierr;\n  lanl_hypre_init();\n  ierr = HYPRE_IJMatrixCreate")
        s = s.replace("{\n  int ierr;\n  ierr = HYPRE_IJVectorCreate",
                      "{\n  int ierr;\n  lanl_hypre_init();\n  ierr = HYPRE_IJVectorCreate")
        open(hx, 'w').write(s)
PYEOF

# Stub scipy (only probed by CMake configure; the checks below use h5py/numpy).
mkdir -p "$SCRATCH/pyshim/scipy"
echo "__version__ = '1.5.0'" > "$SCRATCH/pyshim/scipy/__init__.py"

# Rebuild petaca with the gfortran PR93762 workaround disabled (the prebuilt
# library segfaults on get(..., stat=) without errmsg=).
PETACA_TGZ=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz 2>/dev/null | head -1 || true)
PETACA_LIB=""
if [[ -n "$PETACA_TGZ" ]]; then
  mkdir -p "$SCRATCH/petaca-src"
  tar -xzf "$PETACA_TGZ" -C "$SCRATCH/petaca-src" --strip-components=1
  python3 - "$SCRATCH/petaca-src/src/parameter_list_type.F90" <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("""#ifdef GNU_PR93762
    character(:), allocatable :: errmsg
#else
    character(:), allocatable, intent(out), optional :: errmsg
#endif
    if (present(stat)) then
      stat = 1
#ifdef GNU_PR93762
      errmsg = errmsg_
#else
      if (present(errmsg)) errmsg = errmsg_
#endif""", """    character(:), allocatable, intent(out), optional :: errmsg
    if (present(stat)) then
      stat = 1
      if (present(errmsg)) errmsg = errmsg_""")
open(p, 'w').write(s)
PYEOF
  if cmake -S "$SCRATCH/petaca-src" -B "$SCRATCH/petaca-build" -G Ninja \
       -DCMAKE_BUILD_TYPE=Release -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
       -DCMAKE_PREFIX_PATH=/opt/truchas-tpl -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF \
       > "$SCRATCH/petaca.log" 2>&1 \
     && cmake --build "$SCRATCH/petaca-build" --parallel "$(getconf _NPROCESSORS_ONLN)" --target petaca \
       >> "$SCRATCH/petaca.log" 2>&1; then
    PETACA_LIB="$SCRATCH/petaca-build/src"
  else
    tail -20 "$SCRATCH/petaca.log"
    fail "could not rebuild petaca compatibility library"
  fi
fi

# ---------------------------------------------------------------------------
# 2. Configure + build the truchas executable.
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$TREE"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export PYTHONPATH="$SCRATCH/pyshim${PYTHONPATH:+:$PYTHONPATH}"

if ! /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1; then
  tail -30 "$SCRATCH/configure.log"; fail "configure failed"
fi
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build-pre.log" 2>&1 || true
build_ok=0
for attempt in 1 2 3 4; do
  if /opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1; then build_ok=1; break; fi
done
if [[ $build_ok != 1 ]]; then
  grep -E "Error|FAILED" -A4 "$SCRATCH/build.log" | head -60
  fail "build failed"
fi

EXE=$(ls "$SCRATCH"/build/src/truchas/t-* 2>/dev/null | while read -r f; do [[ -f $f && -x $f ]] && echo "$f"; done | head -1)
[[ -n "$EXE" ]] || fail "truchas executable not found"


{
  echo "export LD_LIBRARY_PATH=\"$PETACA_LIB\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\""
  echo "export TRUCHAS_EXE=\"$EXE\""
} > "$SCRATCH/env.sh"
echo "Built: $EXE"
echo "To run:  source $SCRATCH/env.sh; cd CASE_DIR; mpirun -np N \$TRUCHAS_EXE deck.inp"
HELPER_EOF
chmod +x "$DEST/truchas-compat-build.sh"
echo "installed $DEST/truchas-compat-build.sh"
