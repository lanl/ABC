#!/bin/bash
# Environment setup for the inflow_material task.
#
# The prebuilt TPL stack in this image (HDF5 1.14, HYPRE 2.31, modern Petaca,
# gfortran 11, Python 3) is newer than this 2019 Truchas tree expects, so the
# stock configure/build scripts cannot build the tree as-is.  This script
# installs a helper, `truchas-legacy-build`, that copies a tree into a scratch
# directory, applies build-compatibility shims there (no physics code is
# touched; the original tree is never modified), configures, and builds the
# Truchas executable.
set -u

DEST=/opt/truchas-tools
if ! { mkdir -p "$DEST" 2>/dev/null && [ -w "$DEST" ]; }; then
  DEST=/usr/local/bin
  if ! { mkdir -p "$DEST" 2>/dev/null && [ -w "$DEST" ]; }; then
    DEST=/tmp/truchas-legacy-tools; mkdir -p "$DEST"
  fi
fi

cat > "$DEST/truchas-legacy-compat.py" <<'PYEOF'
#!/usr/bin/env python3
"""Apply toolchain-compatibility shims to a scratch copy of a 2019-era Truchas
tree so it builds against the modern TPL stack (HDF5 1.14, HYPRE 2.31, modern
Petaca, gfortran 11, Python 3) shipped in this container.  None of these shims
touch flow / volume-tracking physics code."""
import os, re, sys

root = sys.argv[1]

def edit(rel, fn):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return
    with open(p) as f:
        s = f.read()
    t = fn(s)
    if t != s:
        with open(p, 'w') as f:
            f.write(t)

cfg = os.path.join(root, 'config', 'linux-gcc.cmake')
with open(cfg, 'w') as f:
    f.write('''set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -w" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -w -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
''')

def top(s):
    s = s.replace('find_package(PythonLibs REQUIRED)', '#find_package(PythonLibs REQUIRED)')
    s = re.sub(r'^find_package\(NumPy\)', '#find_package(NumPy)', s, flags=re.M)
    s = re.sub(r'find_package\(Exodus "[0-9]+"\)', 'find_package(Exodus)', s)
    s = re.sub(r'# SWIG program\nfind_package\(SWIG\).*?endif\(\)\nif\(NOT SWIG_FOUND\)\n.*?endif\(\)\n', '', s, flags=re.S)
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\(python\)', '#add_subdirectory(python)', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: s.replace('set(ENABLE_Python  ON)', 'set(ENABLE_Python  OFF)'))

def rettype(pairs):
    def fn(s):
        for name, t in pairs:
            s = re.sub(r'^(\s*)(hid_t|herr_t)(\s+)' + re.escape(name) + r'\(',
                       lambda m: m.group(1) + t + m.group(3) + name + '(', s, flags=re.M)
        return s
    return fn
d = 'src/packages/danu/src/'
edit(d + 'dataset.c', rettype([('danu_data_read_int', 'herr_t'), ('danu_data_read_strings', 'herr_t'),
                               ('danu_data_read_strings2', 'herr_t')]))
edit(d + 'link.c', rettype([('danu_link_create_soft', 'herr_t'), ('danu_link_create_hard', 'herr_t'),
                            ('danu_link_create_external', 'herr_t')]))
edit(d + 'mesh.c', rettype([('mesh_create_coordinates', 'herr_t'), ('mesh_create_connectivity', 'hid_t')]))

edit('src/truchas/utilities/integer_set_type.F90',
     lambda s: re.sub(r'^(\s*)elemental subroutine set_add \(', r'\1subroutine set_add (', s, flags=re.M))

edit('src/truchas/flow/algebraic_turb_model_type.F90',
     lambda s: s.replace("this%cmu, 0.05_r8)", "this%cmu, default=0.05_r8)")
                .replace("this%ke_fraction, 0.1_r8)", "this%ke_fraction, default=0.1_r8)"))

def mm(s):
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))",
                  "block; type(any_mesh) :: am_tmp; am_tmp%mesh => smesh; call plist%set ('mesh', am_tmp); end block")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))",
                  "block; type(any_mesh) :: am_tmp; am_tmp%mesh => umesh; call plist%set ('mesh', am_tmp); end block")
    s = s.replace("call plist%set ('mesh', any_mesh())",
                  "block; type(any_mesh) :: am_tmp; call plist%set ('mesh', am_tmp); end block")
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)

edit('src/truchas/flow/turbulence_models.F90',
     lambda s: s.replace("call pp%get('type', model, stat=stat)",
                         "if (pp%is_parameter('type')) then\n      call pp%get('type', model)\n"
                         "      stat = 0\n    else\n      stat = 1\n    end if"))

def hyp(s):
    if 'abcrunner_hypre_init' in s:
        return s
    return s + '\n#include "HYPRE_utilities.h"\nstatic void __attribute__((constructor)) abcrunner_hypre_init(void) { HYPRE_Init(); }\n'
edit('src/truchas/solver/hypre_ext.c', hyp)
PYEOF

cat > "$DEST/truchas-legacy-build" <<'SHEOF'
#!/bin/bash
# usage: truchas-legacy-build [SOURCE_TREE] [SCRATCH_DIR]
#   SOURCE_TREE defaults to /workspace/truchas (or /workspace if that is the tree)
#   SCRATCH_DIR defaults to /tmp/truchas-legacy
# Copies SOURCE_TREE to SCRATCH_DIR/src, applies build-compatibility shims to
# the copy, configures into SCRATCH_DIR/build and builds the truchas executable.
# Re-running re-syncs the copy and rebuilds incrementally.  Prints the path of
# the executable on success.  Run it with: mpirun -np N <exe> deck.inp
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-}"
if [[ -z $src ]]; then
  if [[ -f /workspace/truchas/CMakeLists.txt ]]; then src=/workspace/truchas; else src=/workspace; fi
fi
scratch="${2:-/tmp/truchas-legacy}"
mkdir -p "$scratch/src"
rsync -a --delete --exclude .git --exclude '/build*/' "$src/" "$scratch/src/"
python3 "$here/truchas-legacy-compat.py" "$scratch/src"
export TRUCHAS_SOURCE_DIR="$scratch/src" TRUCHAS_BUILD_DIR="$scratch/build" TRUCHAS_INSTALL_DIR="$scratch/install"
if [[ ! -f $scratch/build/CMakeCache.txt ]]; then
  /opt/truchas-tools/configure-truchas.sh Release > "$scratch/configure.log" 2>&1 || { tail -40 "$scratch/configure.log"; exit 1; }
fi
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$scratch/build.log" 2>&1 || { tail -60 "$scratch/build.log"; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe >> "$scratch/build.log" 2>&1 || { grep -E "FAILED|Error" -A8 "$scratch/build.log" | head -80; exit 1; }
ls "$scratch"/build/src/truchas/t-* | head -1
SHEOF
chmod +x "$DEST/truchas-legacy-build"
echo "installed $DEST/truchas-legacy-build"
exit 0
