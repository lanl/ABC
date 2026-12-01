#!/bin/bash
# Environment setup: installs a helper that builds this (2019-era) Truchas tree
# with the container's modern toolchain. The stock configure script expects
# config/linux-gcc.cmake and a few toolchain workarounds that this tree lacks.
# The helper never modifies the source tree: it builds a patched private copy.
set -euo pipefail
H=/tmp/truchas-compat
mkdir -p "$H/bin"
cat > "$H/compat.py" <<'PYEOF'
import os, sys
os.chdir(sys.argv[1])
cfg = open('config/gcc-opt.cmake').read()
cfg += '\nset(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch" CACHE STRING "Fortran compile flags" FORCE)\nset(CMAKE_C_FLAGS "-DH5_USE_18_API" CACHE STRING "C flags" FORCE)\n'
open('config/linux-gcc.cmake', 'w').write(cfg)
import re
def edit(p, f):
    if not os.path.exists(p): return
    s = open(p).read(); t = f(s)
    if t != s: open(p, 'w').write(t)
def top(s):
    s = s.replace('find_package(PythonLibs REQUIRED)', '')
    s = s.replace('find_package(NumPy)', '')
    s = re.sub(r'# SWIG program\nfind_package\(SWIG\).*?endif\(\)\n.*?endif\(\)\n', '', s, flags=re.S)
    s = s.replace('if(NOT SWIG_FOUND)\n  message(FATAL_ERROR "Could NOT find a suitable swig executable")\nendif()\n', '')
    s = s.replace('add_subdirectory(test)\n', '')
    s = s.replace('find_package(HDF5 "1.8.8" COMPONENTS C HL)', '''set(HDF5_FOUND True)
set(HDF5_IS_PARALLEL True)
set(HDF5_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include ${MPI_C_INCLUDE_DIRS})
set(HDF5_C_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so ${MPI_C_LIBRARIES})
set(HDF5_HL_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so)
set(HDF5_LIBRARIES ${HDF5_C_LIBRARIES})
set(HDF5_HL_FOUND True)
set(HDF5_VERSION 1.14.4)''')
    s = s.replace('find_package(Exodus "514")', '''set(EXODUS_FOUND True)
set(EXODUS_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include ${NETCDF_C_INCLUDE_DIRS})
add_library(exodus UNKNOWN IMPORTED)
set_target_properties(exodus PROPERTIES IMPORTED_LOCATION "${TRUCHAS_TPL_DIR}/lib/libexodus.so" INTERFACE_INCLUDE_DIRECTORIES "${EXODUS_INCLUDE_DIRS}" INTERFACE_LINK_LIBRARIES "${NETCDF_C_LIBRARIES}")
set(EXODUS_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libexodus.so ${NETCDF_C_LIBRARIES})''')
    return s
edit('CMakeLists.txt', top)
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))
edit('src/CMakeLists.txt', lambda s: s.replace('add_subdirectory(python)', '').replace('add_subdirectory(tools)', ''))
def ds(s):
    s = s.replace('\n hid_t danu_data_read_int(', '\n herr_t danu_data_read_int(')
    s = s.replace('\nhid_t danu_data_read_strings(', '\nherr_t danu_data_read_strings(')
    s = s.replace('\nhid_t danu_data_read_strings2(', '\nherr_t danu_data_read_strings2(')
    return s
edit('src/packages/danu/src/dataset.c', ds)
edit('src/packages/danu/src/link.c', lambda s: re.sub(r'\nhid_t danu_link_create_(soft|hard|external)\(', r'\nherr_t danu_link_create_\1(', s))
edit('src/packages/danu/src/mesh.c', lambda s: s.replace('\nhid_t mesh_create_coordinates(', '\nherr_t mesh_create_coordinates(').replace('\nherr_t mesh_create_connectivity(', '\nhid_t mesh_create_connectivity('))
def turb(s):
    return re.sub(r"(params%get\(\s*'(?:cmu|ke fraction)'\s*,\s*this%\w+\s*,\s*)(?!default)([0-9.eEdD+-]+_r8\s*\))", r"\1default=\2", s)
import os
if os.path.exists('src/truchas/flow/algebraic_turb_model_type.F90'):
    edit('src/truchas/flow/algebraic_turb_model_type.F90', turb)
def mm(s):
    if 'type(any_mesh) :: box_' in s: return s
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "box_%mesh => smesh; call plist%set ('mesh', box_)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "box_%mesh => umesh; call plist%set ('mesh', box_)")
    s = s.replace("call plist%set ('mesh', any_mesh())", "call plist%set ('mesh', box_)")
    s = s.replace("    logical :: enabled, em_mesh\n", "    logical :: enabled, em_mesh\n    type(any_mesh) :: box_\n", 1)
    s = s.replace("    integer, intent(in) :: lun\n\n    type(parameter_list), pointer :: plist\n", "    integer, intent(in) :: lun\n\n    type(parameter_list), pointer :: plist\n    type(any_mesh) :: box_\n", 1)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
edit('src/truchas/setup/initialize/init_module.F90', lambda s: s.replace("eps = 2*epsilon(1.0_r8) ! I'm uncertain", "eps = 1.0e-12_r8 ! I'm uncertain"))
edit('src/truchas/flow/turbulence_models.F90', lambda s: s.replace("call pp%get('type', model, stat=stat)", "stat = 1\n    if (pp%is_parameter('type')) then\n      call pp%get('type', model)\n      stat = 0\n    end if"))
def hx(s):
    if 'HYPRE_Initialized()' in s: return s
    s = s.replace('  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD,', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJMatrixCreate(MPI_COMM_WORLD,')
    s = s.replace('  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD,', '  if (!HYPRE_Initialized()) HYPRE_Initialize();\n  ierr = HYPRE_IJVectorCreate(MPI_COMM_WORLD,')
    return s
edit('src/truchas/solver/hypre_ext.c', hx)
def bff(s):
    s = s.replace("    this%farray(:size(ftmp)) = ftmp\n    this%farray(size(ftmp)+1)%f = f\n",
                  "    block\n      integer :: n_\n      do n_ = 1, size(ftmp)\n        call move_alloc(ftmp(n_)%f, this%farray(n_)%f)\n      end do\n    end block\n    allocate(this%farray(size(ftmp)+1)%f, source=f)\n")
    return s
edit('src/truchas/mesh_functions/bndry_face_func_type.F90', bff)
def fbf(s):
    s = s.replace("      call plist%get(param, const, stat=stat)\n      if (stat == 0) then ! it is a real constant\n        call alloc_const_scalar_func(f, const)",
"      block\n        class(*), allocatable :: a_\n        call plist%get_any(param, a_)\n        stat = 1\n        select type (a_)\n        type is (real(r8))\n          const = a_\n          stat = 0\n        end select\n      end block\n      if (stat == 0) then ! it is a real constant\n        call alloc_const_scalar_func(f, const)")
    s = s.replace("      call plist%get(param, const, stat=stat)\n      if (stat == 0) then ! it is a real constant\n        call alloc_const_vector_func(f, const)",
"      stat = 1\n      if (plist%is_vector(param)) then\n        call plist%get(param, const)\n        stat = 0\n      end if\n      if (stat == 0) then ! it is a real constant\n        call alloc_const_vector_func(f, const)")
    return s
edit('src/truchas/flow/flow_bc_factory_type.F90', fbf)
PYEOF
cat > "$H/bin/build-compat.sh" <<'SHEOF'
#!/bin/bash
# usage: build-compat.sh [SOURCE_TREE]
# Copies SOURCE_TREE (default: $TRUCHAS_SOURCE_DIR or /workspace) to
# /tmp/truchas-compat/src, applies toolchain-compatibility shims, then
# configures and builds the truchas executable into /tmp/truchas-compat/build.
set -euo pipefail
H=/tmp/truchas-compat
SRC=${1:-${TRUCHAS_SOURCE_DIR:-/workspace/truchas}}
[[ -f $SRC/CMakeLists.txt ]] || SRC=/workspace
[[ -f $SRC/CMakeLists.txt ]] || { echo "no Truchas tree found" >&2; exit 1; }
mkdir -p "$H/src"
rsync -a --delete --exclude .git "$SRC/" "$H/src/"
python3 "$H/compat.py" "$H/src"
export TRUCHAS_SOURCE_DIR=$H/src TRUCHAS_BUILD_DIR=$H/build TRUCHAS_INSTALL_DIR=$H/install
[[ -f $H/build/CMakeCache.txt ]] || /opt/truchas-tools/configure-truchas.sh Release > "$H/configure.log" 2>&1 || { tail -30 "$H/configure.log"; exit 1; }
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$H/build0.log" 2>&1 || { tail -30 "$H/build0.log"; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$H/build.log" 2>&1 || { grep -E -A12 "^FAILED|Error" "$H/build.log" | head -80; exit 1; }
BIN=$(ls "$H"/build/src/truchas/t-* | head -1)
echo "built: $BIN"
echo "run e.g.: cd <case dir> && mpirun --oversubscribe -np 4 $BIN input.inp"
SHEOF
chmod +x "$H/bin/build-compat.sh"
if [[ -w /usr/local/bin ]]; then ln -sf "$H/bin/build-compat.sh" /usr/local/bin/truchas-build-compat; fi
echo "installed $H/bin/build-compat.sh"
