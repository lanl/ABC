#!/bin/bash
# Environment setup: installs /opt/truchas-tools/legacy-build.sh, a helper that
# builds this 2019-vintage Truchas tree against the container's modern TPLs by
# copying it to a scratch directory and applying build-compatibility shims there.
set -euo pipefail
TOOLS=/opt/truchas-tools
mkdir -p "$TOOLS"
cat > "$TOOLS/legacy-compat.py" <<'PYEOF'
#!/usr/bin/env python3
# Apply build-compatibility shims to a scratch copy of a 2019-vintage Truchas
# tree so it configures and builds against the container's modern TPL stack
# (HDF5 1.14, Exodus 8.25, petaca 25.06, HYPRE 2.31, gfortran 11, Python 3).
# None of these touch the flow discretization.
import os, re, stat, sys

src = sys.argv[1]
fake = sys.argv[2]

def rd(p):
    with open(os.path.join(src, p)) as f:
        return f.read()

def wr(p, s):
    with open(os.path.join(src, p), 'w') as f:
        f.write(s)

def sub(p, old, new, count=0, regex=False):
    full = os.path.join(src, p)
    if not os.path.exists(full):
        print('compat: missing %s' % p)
        return
    s = rd(p)
    if regex:
        s2 = re.sub(old, new, s, count=count, flags=re.M)
    else:
        s2 = s.replace(old, new) if count == 0 else s.replace(old, new, count)
    if s2 == s:
        print('compat: pattern not applied in %s' % p)
    wr(p, s2)

# --- fake helper files -------------------------------------------------------
for d in ('include', 'bin', 'swiglib', 'exo'):
    os.makedirs(os.path.join(fake, d), exist_ok=True)
open(os.path.join(fake, 'include', 'Python.h'), 'w').close()
open(os.path.join(fake, 'swiglib', 'swig.swg'), 'w').close()
swig = os.path.join(fake, 'bin', 'swig')
with open(swig, 'w') as f:
    f.write('#!/bin/sh\ncase "$1" in\n  -swiglib) echo %s/swiglib ;;\n'
            '  *) echo; echo "SWIG Version 2.0.12" ;;\nesac\n' % fake)
os.chmod(swig, 0o755)
with open(os.path.join(fake, 'exo', 'exodusII.h'), 'w') as f:
    f.write('#if 0\n#define EX_API_VERS_NODOT 825\n#endif\n'
            '#include "/opt/truchas-tpl/include/exodusII.h"\n')

# --- compiler config expected by configure-truchas.sh -------------------------
cfg = """set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz" CACHE STRING "" FORCE)
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/python3.10/config-3.10-x86_64-linux-gnu/libpython3.10.so CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR {fake}/include CACHE PATH "")
set(SWIG_EXECUTABLE {fake}/bin/swig CACHE FILEPATH "")
set(ENABLE_Python OFF CACHE BOOL "")
set(NUMPY_VERSION 1.21.5 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS {fake}/include CACHE PATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_INCLUDE_DIR {fake}/exo CACHE PATH "")
""".format(fake=fake)
wr('config/linux-gcc.cmake', cfg)

# --- source shims ---------------------------------------------------------------
sub('src/CMakeLists.txt', r'^add_subdirectory\(python\)', '#add_subdirectory(python)', regex=True)

d = 'src/packages/danu/src/'
sub(d + 'dataset.c', r'^ hid_t danu_data_read_int\(', ' herr_t danu_data_read_int(', regex=True)
sub(d + 'dataset.c', r'^hid_t danu_data_read_strings', 'herr_t danu_data_read_strings', regex=True)
sub(d + 'link.c', r'^hid_t danu_link_create_', 'herr_t danu_link_create_', regex=True)
sub(d + 'mesh.c', r'^hid_t mesh_create_coordinates\(', 'herr_t mesh_create_coordinates(', regex=True)
sub(d + 'mesh.c', r'^herr_t mesh_create_connectivity\(', 'hid_t mesh_create_connectivity(', regex=True)

sub('src/truchas/flow/algebraic_turb_model_type.F90',
    r"(call params%get\('cmu', this%cmu, )(0\.05_r8\))", r"\1default=\2", regex=True)
sub('src/truchas/flow/algebraic_turb_model_type.F90',
    r"(call params%get\('ke fraction', this%ke_fraction, )(0\.1_r8\))", r"\1default=\2", regex=True)

p = 'src/truchas/flow/turbulence_models.F90'
if 'compat_errmsg' not in rd(p):
  sub(p, "    character(:), allocatable :: model\n",
       "    character(:), allocatable :: model, compat_errmsg\n", count=1)
  sub(p, "call pp%get('type', model, stat=stat)",
       "call pp%get('type', model, stat=stat, errmsg=compat_errmsg)")

p = 'src/truchas/distributed_mesh/mesh_manager.F90'
s = rd(p)
if 'compat_box' in s:
    s = None
if s is not None:
  s = s.replace("call plist%set ('mesh', any_mesh(smesh))",
                "compat_box%mesh => smesh\n          call plist%set ('mesh', compat_box)")
  s = s.replace("call plist%set ('mesh', any_mesh(umesh))",
                "compat_box%mesh => umesh\n          call plist%set ('mesh', compat_box)")
  s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', compat_box)")
  s = s.replace("    type(parameter_list_iterator) :: piter\n    type(unstr_mesh), pointer :: umesh",
                "    type(parameter_list_iterator) :: piter\n    type(any_mesh) :: compat_box\n    type(unstr_mesh), pointer :: umesh", 1)
  s = re.sub(r"(subroutine read_truchas_mesh_namelists.*?type\(parameter_list\), pointer :: plist\n)",
             r"\1    type(any_mesh) :: compat_box\n", s, count=1, flags=re.S)
  wr(p, s)

p = 'src/truchas/mesh_functions/bndry_face_func_type.F90'
if 'compat_i' not in rd(p):
 sub(p, """    allocate(this%farray(size(ftmp)+1))
    this%farray(:size(ftmp)) = ftmp
    this%farray(size(ftmp)+1)%f = f
""", """    allocate(this%farray(size(ftmp)+1))
    do compat_i = 1, size(ftmp)
      call move_alloc(ftmp(compat_i)%f, this%farray(compat_i)%f)
    end do
    allocate(this%farray(size(ftmp)+1)%f, source=f)
""")
 sub(p, "    type(scalar_func_box), allocatable :: ftmp(:)\n",
       "    type(scalar_func_box), allocatable :: ftmp(:)\n    integer :: compat_i\n", count=1)

if 'HYPRE_Initialized' not in rd('src/truchas/solver/hypre_ext.c'):
 sub('src/truchas/solver/hypre_ext.c',
    "  int ierr;\n  ierr = HYPRE_IJMatrixCreate(",
    "  int ierr;\n  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(", count=1)
print('compat: done')
PYEOF
cat > "$TOOLS/legacy-build.sh" <<'SHEOF'
#!/bin/bash
# usage: legacy-build.sh [SOURCE_DIR] [WORK_DIR]
# Copies SOURCE_DIR (default: $TRUCHAS_SOURCE_DIR or /workspace/truchas) into
# WORK_DIR/src (default WORK_DIR: /tmp/truchas-legacy), applies build
# compatibility shims to the copy, configures (Release) and builds the truchas
# executable in WORK_DIR/build. Prints the executable path on the last line.
set -euo pipefail
SRC=${1:-${TRUCHAS_SOURCE_DIR:-/workspace/truchas}}
WORK=${2:-/tmp/truchas-legacy}
mkdir -p "$WORK/src" "$WORK/fake" "$WORK/install"
rsync -a --delete --exclude .git --exclude 'build*/' "$SRC/" "$WORK/src/"
python3 /opt/truchas-tools/legacy-compat.py "$WORK/src" "$WORK/fake"
export TRUCHAS_SOURCE_DIR="$WORK/src" TRUCHAS_BUILD_DIR="$WORK/build" TRUCHAS_INSTALL_DIR="$WORK/install"
[[ -f "$WORK/build/CMakeCache.txt" ]] || /opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log"; exit 1; }
ok=0
for i in 1 2 3; do
  if /opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$WORK/build.log" 2>&1 \
     && /opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$WORK/build.log" 2>&1; then ok=1; break; fi
done
[[ $ok == 1 ]] || { grep -E "error|Error" -A4 "$WORK/build.log" | head -60; exit 1; }
for c in "$WORK"/build/src/truchas/t-*; do [[ -f "$c" && -x "$c" ]] && exe=$c; done
echo "$exe"
SHEOF
chmod +x "$TOOLS/legacy-build.sh"
echo "build_env: installed $TOOLS/legacy-build.sh"
