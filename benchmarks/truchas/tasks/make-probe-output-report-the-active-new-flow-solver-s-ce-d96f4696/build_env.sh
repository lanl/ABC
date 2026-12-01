#!/bin/bash
# Environment setup for the Truchas probe-output task.
# The image's toolchain (gfortran-11, HYPRE 2.31, newer HDF5/Exodus/Petaca, no
# scipy) needs a few small build-compatibility adjustments to this 2019-era
# source tree.  They are applied in place, idempotently, and do not touch the
# probe/diagnostics code.
set -uo pipefail

find_root() {
  local c
  for c in "${ABC_RUNNER_WORKSPACE:-}" "${ABC_RUNNER_WORKSPACE:-}/truchas" "${TRUCHAS_SOURCE_DIR:-}" /workspace /workspace/truchas; do
    [[ -n "$c" && -f "$c/CMakeLists.txt" && -d "$c/src/truchas" ]] && { echo "$c"; return 0; }
  done
  return 1
}

ROOT="$(find_root)" || { echo "build_env: Truchas tree not found; nothing to do"; exit 0; }

python3 - "$ROOT" <<'PYEOF'
import os, re, sys
root = sys.argv[1]
def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    s = open(p).read()
    t = fn(s)
    if t != s:
        open(p, 'w').write(t)
cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
if not os.path.isfile(cfg):
    open(cfg, 'w').write('''set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "Fortran compile flags")
set(HDF5_NO_FIND_PACKAGE_CONFIG_FILE TRUE CACHE BOOL "")
set(HDF5_C_COMPILER_EXECUTABLE /usr/bin/false CACHE FILEPATH "")
set(HDF5_C_INCLUDE_DIR /opt/truchas-tpl/include CACHE PATH "")
set(HDF5_C_LIBRARY_hdf5 /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_C_LIBRARY_hdf5_hl /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_HL_LIBRARY_hdf5_hl /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')
edit('CMakeLists.txt', lambda s: re.sub(r'(?m)^find_python_package\(scipy[^\n]*\)', '', s))
edit('cmake/Modules/FindExodus.cmake', lambda s: s.replace('search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)'))
edit('src/truchas/utilities/integer_set_type.F90', lambda s: s.replace('  elemental subroutine set_add (this, value)', '  subroutine set_add (this, value)'))
edit('src/truchas/flow/algebraic_turb_model_type.F90', lambda s: s.replace("params%get('cmu', this%cmu, 0.05_r8)", "params%get('cmu', this%cmu, default=0.05_r8)").replace("params%get('ke fraction', this%ke_fraction, 0.1_r8)", "params%get('ke fraction', this%ke_fraction, default=0.1_r8)"))
def mm(s):
    if "any_mesh(smesh))" not in s and "any_mesh(umesh))" not in s:
        return s
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "compat_box%mesh => smesh; call plist%set ('mesh', compat_box)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "compat_box%mesh => umesh; call plist%set ('mesh', compat_box)")
    s = s.replace("    type(simpl_mesh), pointer :: smesh\n", "    type(simpl_mesh), pointer :: smesh\n    type(any_mesh) :: compat_box\n", 1)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
def stat_fix(s):
    if 'compat_errmsg' in s:
        return s
    t = re.sub(r"(call (?:pp|plist)%get\([^\n]*?), stat=stat\)", r"\1, stat=stat, errmsg=compat_errmsg)", s)
    if t != s:
        t = t.replace("  implicit none\n  private\n", "  implicit none\n  private\n  character(:), allocatable, save :: compat_errmsg\n", 1)
    return t
edit('src/truchas/flow/turbulence_models.F90', stat_fix)
edit('src/truchas/flow/flow_bc_factory_type.F90', stat_fix)
def hy(s):
    if 'compat_hypre_initialized' in s:
        return s
    init = "  static int compat_hypre_initialized = 0;\n  if (!compat_hypre_initialized) { HYPRE_Init(); compat_hypre_initialized = 1; }\n"
    for fn in ('HYPRE_IJMatrixCreate(', 'HYPRE_IJVectorCreate('):
        s = s.replace("{\n  int ierr;\n  ierr = " + fn, "{\n  int ierr;\n" + init + "  ierr = " + fn, 1)
    return s
edit('src/truchas/solver/hypre_ext.c', hy)
PYEOF
echo "build_env: compatibility adjustments applied to $ROOT"
exit 0
