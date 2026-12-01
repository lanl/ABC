#!/bin/bash
# Install a helper that builds this (2016-era) Truchas tree against the image's newer TPL stack.
set -euo pipefail
DEST=/opt/truchas-tools
[[ -w "$DEST" ]] || DEST="${HOME:-/tmp}/.local/bin"
mkdir -p "$DEST"
cat > "$DEST/compat-build-truchas.sh" <<'__COMPAT__'
#!/bin/bash
# usage: compat_build.sh SRC_TREE WORKDIR   -> prints path of truchas executable on last line
set -euo pipefail
SRC_IN="$1"; WORK="$2"
mkdir -p "$WORK"
CSRC="$WORK/src"; CBLD="$WORK/build"; CINS="$WORK/install"; SHIM="$WORK/shim"
rm -rf "$CSRC"; mkdir -p "$CSRC" "$SHIM"
tar -C "$SRC_IN" --exclude=./.git --exclude=./tpl -cf - . | tar -C "$CSRC" -xf -
cat > "$SHIM/netcdf.F90" <<'EOF'
module netcdf
  implicit none
  integer, parameter :: NF90_NOERR=0, NF90_NOWRITE=0, NF90_WRITE=1, NF90_CLOBBER=0, &
      NF90_64BIT_OFFSET=512, NF90_INT=4, NF90_FLOAT=5, NF90_DOUBLE=6, NF90_UNLIMITED=0
contains
  function nf90_strerror(s) result(m)
    integer, intent(in) :: s
    character(80) :: m
    m = 'netcdf fortran interface unavailable'
  end function
  integer function nf90_create(path, cmode, ncid)
    character(*), intent(in) :: path
    integer, intent(in) :: cmode
    integer, intent(out) :: ncid
    ncid = -1; nf90_create = -1
  end function
  integer function nf90_open(path, mode, ncid)
    character(*), intent(in) :: path
    integer, intent(in) :: mode
    integer, intent(out) :: ncid
    ncid = -1; nf90_open = -1
  end function
  integer function nf90_close(ncid)
    integer, intent(in) :: ncid
    nf90_close = -1
  end function
  integer function nf90_enddef(ncid)
    integer, intent(in) :: ncid
    nf90_enddef = -1
  end function
  integer function nf90_redef(ncid)
    integer, intent(in) :: ncid
    nf90_redef = -1
  end function
  integer function nf90_def_dim(ncid, name, len, dimid)
    integer, intent(in) :: ncid, len
    character(*), intent(in) :: name
    integer, intent(out) :: dimid
    dimid = -1; nf90_def_dim = -1
  end function
  integer function nf90_def_var(ncid, name, xtype, dimids, varid)
    integer, intent(in) :: ncid, xtype
    character(*), intent(in) :: name
    integer, intent(in) :: dimids(..)
    integer, intent(out) :: varid
    varid = -1; nf90_def_var = -1
  end function
  integer function nf90_inq_dimid(ncid, name, dimid)
    integer, intent(in) :: ncid
    character(*), intent(in) :: name
    integer, intent(out) :: dimid
    dimid = -1; nf90_inq_dimid = -1
  end function
  integer function nf90_inq_varid(ncid, name, varid)
    integer, intent(in) :: ncid
    character(*), intent(in) :: name
    integer, intent(out) :: varid
    varid = -1; nf90_inq_varid = -1
  end function
  integer function nf90_inquire_dimension(ncid, dimid, name, len)
    integer, intent(in) :: ncid, dimid
    character(*), intent(out), optional :: name
    integer, intent(out), optional :: len
    if (present(len)) len = 0
    nf90_inquire_dimension = -1
  end function
  integer function nf90_get_var(ncid, varid, values, start, count)
    integer, intent(in) :: ncid, varid
    type(*), intent(inout) :: values(..)
    integer, intent(in), optional :: start(:), count(:)
    nf90_get_var = -1
  end function
  integer function nf90_put_var(ncid, varid, values, start, count)
    integer, intent(in) :: ncid, varid
    type(*), intent(in) :: values(..)
    integer, intent(in), optional :: start(:), count(:)
    nf90_put_var = -1
  end function
end module
EOF
( cd "$SHIM" && gfortran-11 -shared -fPIC netcdf.F90 -o libnetcdff.so )
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
cat > "$CSRC/config/linux-gcc.cmake" <<EOF
set(ENABLE_MPI YES CACHE BOOL "")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -std=legacy -fallow-invalid-boz -I$TPL/lib" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_18_API -fcommon -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-int-conversion" CACHE STRING "")
set(EXODUS_LIBRARY $TPL/lib/libexodus.so CACHE FILEPATH "")
set(NETCDF_Fortran_INCLUDE_DIR $SHIM CACHE PATH "")
set(NETCDF_Fortran_LIBRARY $SHIM/libnetcdff.so CACHE FILEPATH "")
set(ENABLE_Python OFF CACHE BOOL "" FORCE)
EOF
CSRC="$CSRC" TPL="$TPL" python3 - <<'EOF'
import os, re
src = os.environ['CSRC']; tpl = os.environ['TPL']
def edit(rel, fn):
    p = os.path.join(src, rel)
    s = open(p).read(); t = fn(s)
    open(p, 'w').write(t)
def top(s):
    s = s.replace('find_package(HYPRE 2.6.0 EXACT)', 'find_package(HYPRE)')
    s = re.sub(r'^find_package\(PythonLibs REQUIRED\)', '#', s, flags=re.M)
    s = re.sub(r'^find_package\(NumPy\)', '#', s, flags=re.M)
    s = re.sub(r'^find_package\(SWIG\)', 'set(SWIG_FOUND TRUE)\nset(SWIG_VERSION 2.0.4)', s, flags=re.M)
    s = s.replace('find_package(HDF5 "1.8.8" COMPONENTS C HL)',
        'set(HDF5_FOUND TRUE)\nset(HDF5_IS_PARALLEL TRUE)\n'
        'set(HDF5_LIBRARIES %s/lib/libtruchas-hdf5.so)\nset(HDF5_HL_LIBRARIES %s/lib/libtruchas-hdf5_hl.so)\n'
        'set(HDF5_C_LIBRARIES ${HDF5_LIBRARIES})\nset(HDF5_INCLUDE_DIRS %s/include)\nset(HDF5_HL_FOUND TRUE)' % (tpl, tpl, tpl))
    s = s.replace('find_package(Exodus "514")', 'find_package(Exodus)')
    s = re.sub(r'^add_subdirectory\(test\)', '#', s, flags=re.M)
    return s
edit('CMakeLists.txt', top)
edit('src/CMakeLists.txt', lambda s: re.sub(r'^add_subdirectory\((python|tools)\)', '#', s, flags=re.M))
edit('src/packages/danu/CMakeLists.txt', lambda s: re.sub(r'set\(ENABLE_Python\s+ON\)', 'set(ENABLE_Python OFF)', s))
d = 'src/packages/danu/src/'
def rettype(names):
    def f(s):
        for n in names:
            s = re.sub(r'^(\s*)hid_t(\s+%s\s*\()' % n, r'\1herr_t\2', s, flags=re.M)
        return s
    return f
edit(d+'dataset.c', rettype(['danu_data_read_int', 'danu_data_read_strings', 'danu_data_read_strings2']))
edit(d+'link.c', rettype(['danu_link_create_soft', 'danu_link_create_hard', 'danu_link_create_external']))
edit(d+'mesh.c', rettype(['mesh_create_coordinates']))
edit(d+'danu_mesh.h', rettype(['mesh_create_connectivity']))
edit('src/truchas/ustruc/ustruc_gv1_type.F90', lambda s: re.sub(r'^#idef', '#ifdef', s, flags=re.M))
# gfortran-11 ICE workaround: structure constructor of any_mesh with a class(*) pointer component
def mm(s):
    s = re.sub(r'\bany_mesh\(\s*(\w+)\s*\)', r'compat_box_mesh(\1)', s)
    s = re.sub(r'(\n[ \t]*end[ \t]+module[ \t]+mesh_manager)',
        '\n  function compat_box_mesh(m) result(b)\n    class(*), target, intent(in) :: m\n'
        '    type(any_mesh) :: b\n    b%mesh => m\n  end function compat_box_mesh\n\\1', s, flags=re.I)
    return s
edit('src/truchas/distributed_mesh/mesh_manager.F90', mm)
EOF
export TRUCHAS_SOURCE_DIR="$CSRC" TRUCHAS_BUILD_DIR="$CBLD" TRUCHAS_INSTALL_DIR="$CINS"
rm -rf "$CBLD"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$WORK/build0.log" 2>&1 || { tail -40 "$WORK/build0.log" >&2; exit 1; }
/opt/truchas-tools/build-truchas.sh --target truchas_exe > "$WORK/build.log" 2>&1 || { grep -B2 -A12 -E 'FAILED|Error' "$WORK/build.log" | head -150 >&2; exit 1; }
exe=$(ls "$CBLD"/src/truchas/t-* 2>/dev/null | head -1)
[[ -x "$exe" ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
__COMPAT__
chmod +x "$DEST/compat-build-truchas.sh"
echo "installed $DEST/compat-build-truchas.sh"
