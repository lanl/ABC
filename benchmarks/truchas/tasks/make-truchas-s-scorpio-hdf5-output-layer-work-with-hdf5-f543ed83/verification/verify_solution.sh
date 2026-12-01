#!/bin/bash
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:-}"
[[ -n "$SRC" ]] || fail "ABC_RUNNER_WORKSPACE not set"
if [[ ! -f "$SRC/CMakeLists.txt" && -f "$SRC/truchas/CMakeLists.txt" ]]; then SRC="$SRC/truchas"; fi
[[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]] || fail "not a Truchas tree: $SRC"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TREE="$SCRATCH/src"
BUILD="$SCRATCH/build"
INST="$SCRATCH/install"
mkdir -p "$TREE" "$BUILD" "$INST" "$SCRATCH/pyshim/scipy" "$SCRATCH/run"

# Copy the solver tree so environment shims never touch it.
( cd "$SRC" && tar --exclude=./.git -cf - . ) | ( cd "$TREE" && tar -xf - ) || fail "could not copy tree"

# --- Environment shims (unrelated to the task) ---
echo "__version__ = '0.0'" > "$SCRATCH/pyshim/scipy/__init__.py"
mkdir -p "$TREE/config"
cat > "$TREE/config/linux-gcc.cmake" <<'EOF'
set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "Fortran compile flags")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
EOF
cat > "$TREE/cmake/Modules/FindExodus.cmake" <<'EOF'
find_path(EXODUS_INCLUDE_DIR exodusII.h)
find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)
set(EXODUS_VERSION 825)
include(FindPackageHandleStandardArgs)
find_package_handle_standard_args(Exodus
                                  REQUIRED_VARS EXODUS_LIBRARY EXODUS_INCLUDE_DIR
                                  VERSION_VAR EXODUS_VERSION)
if(EXODUS_FOUND)
  set(EXODUS_INCLUDE_DIRS ${EXODUS_INCLUDE_DIR} ${NETCDF_C_INCLUDE_DIRS})
  set(EXODUS_LIBRARIES ${EXODUS_LIBRARY} ${NETCDF_C_LIBRARIES})
  list(REMOVE_DUPLICATES EXODUS_INCLUDE_DIRS)
  if(NOT TARGET exodus)
    add_library(exodus UNKNOWN IMPORTED)
    set_target_properties(exodus PROPERTIES
        IMPORTED_LOCATION "${EXODUS_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${EXODUS_INCLUDE_DIRS}"
        INTERFACE_LINK_LIBRARIES "${NETCDF_C_LIBRARIES}")
  endif()
endif()
EOF

export PYTHONPATH="$SCRATCH/pyshim${PYTHONPATH:+:$PYTHONPATH}"
export TRUCHAS_SOURCE_DIR="$TREE" TRUCHAS_BUILD_DIR="$BUILD" TRUCHAS_INSTALL_DIR="$INST"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log" >&2; fail "configure failed"; }

echo "== build truchas_io"
ok=0
for i in 1 2 3; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_io > "$SCRATCH/build.log" 2>&1; then ok=1; break; fi
done
[[ $ok == 1 ]] || { grep -E -A6 "FAILED|Error" "$SCRATCH/build.log" | head -60 >&2; fail "truchas_io build failed"; }

LIBIO=$(find "$BUILD" -name 'libtruchas_io.so' | head -1)
LIBSC=$(find "$BUILD" -name 'libscorpio.so' | head -1)
LIBFE=$(find "$BUILD" -name 'libpgslib_fe.so' | head -1)
LIBPAR=$(find "$BUILD" -name 'libpgslib-par.so' | head -1)
PGSMOD=$(dirname "$(find "$BUILD" -name 'pgslib_module.mod' | head -1)")
H5MOD=$(dirname "$(find "$BUILD" -name 'truchas_h5_outfile.mod' | head -1)")
for v in "$LIBIO" "$LIBSC" "$LIBFE" "$LIBPAR"; do [[ -f "$v" ]] || fail "missing built library"; done

cat > "$SCRATCH/run/drv.f90" <<'EOF'
program drv
  use,intrinsic :: iso_fortran_env, only: int8, int32, real64
  use mpi
  use truchas_h5_outfile
  implicit none
  type(th5_file) :: f
  type(th5_mesh_group) :: mesh
  type(th5_sim_group) :: sim, sim2
  type(th5_seq_group) :: seq
  type(th5_probe) :: probe, probe2, probe3
  integer :: ierr, i, j
  real(real64) :: x(3,8), pd(4,1), pd2(4,2), cf(5), q(2,1)
  integer :: conn(8,1)
  call MPI_Init(ierr)
  do i = 1, 8
    x(:,i) = [real(mod(i-1,2),real64), real(mod((i-1)/2,2),real64), real((i-1)/4,real64)]
  end do
  conn(:,1) = [(i, i=1,8)]
  call f%open('out.h5', 1, .true.)
  call f%add_unstr_mesh_group('DEFAULT', 8, 3, mesh)
  call mesh%write_coordinates(8, x)
  call mesh%write_connectivity(1, conn)
  call f%add_sim_group('MAIN', sim)
  call sim%add_mesh_link('DEFAULT')
  call sim%write_attr('alpha', 7_int32)
  pd(:,1) = [0.5_real64, 1.25_real64, 2.5_real64, 3.75_real64]
  call sim%create_probe('probe1', pd, probe)
  q(:,1) = [-1.0_real64, 42.0_real64]
  call sim%create_probe('probe2', q, probe2)
  pd2(:,1) = [1.5_real64, 11.25_real64, 12.5_real64, 13.75_real64]
  pd2(:,2) = [2.5_real64, 21.25_real64, 22.5_real64, 23.75_real64]
  call probe%write_data(pd2)
  call probe%write_attr('units', 'K')
  q(:,1) = [-2.0_real64, 43.0_real64]
  call probe2%write_data(q)
  do j = 1, 3
    call sim%next_seq_group(10*j, 0.25_real64*j, seq)
    cf = [(real(100*j+i,real64), i=1,5)]
    call seq%write_dist_array('Z_TEMP', 5, cf)
  end do
  call f%add_sim_group('SECOND', sim2)
  call sim2%add_mesh_link('DEFAULT')
  q(:,1) = [7.0_real64, 8.0_real64]
  call sim2%create_probe('p', q, probe3)
  call probe3%write_data(q*2)
  call f%close()
  call MPI_Finalize(ierr)
end program
EOF

cd "$SCRATCH/run"
RP="$(dirname "$LIBIO"):$(dirname "$LIBSC"):$(dirname "$LIBFE"):$(dirname "$LIBPAR"):$TRUCHAS_TPL_DIR/lib"
OMPI_FC=gfortran-11 mpif90 -ffree-line-length-none -I"$H5MOD" -I"$PGSMOD" drv.f90 -o drv \
  "$LIBIO" "$LIBSC" "$LIBFE" "$LIBPAR" "$TRUCHAS_TPL_DIR/lib/libtruchas-hdf5.so" -Wl,-rpath,"$RP" \
  > link.log 2>&1 || { cat link.log >&2; fail "driver compile/link against truchas_h5_outfile failed"; }

echo "== run driver"
timeout 120 ./drv > drv.out 2> drv.err
rc=$?
cat drv.out drv.err | head -60
[[ $rc == 0 ]] || fail "driver exited with status $rc"
if grep -q "HDF5-DIAG" drv.out drv.err; then fail "HDF5 error diagnostics were emitted"; fi
[[ -f out.h5 ]] || fail "no output file"

echo "== check file"
python3 - <<'EOF' || fail "output file content check failed"
import sys, h5py, numpy as np
f = h5py.File('out.h5', 'r')
def req(c, msg):
    if not c:
        print("CHECK FAILED:", msg); sys.exit(1)
for g in ['Meshes/DEFAULT', 'Simulations/MAIN', 'Simulations/SECOND']:
    req(isinstance(f.get(g), h5py.Group), g)
    if g.startswith('Simulations'):
        for s in ['Non-series Data', 'Series Data', 'Probes']:
            req(isinstance(f.get(g + '/' + s), h5py.Group), g + '/' + s)
for s in ['MAIN', 'SECOND']:
    lk = f.get('Simulations/%s/Mesh' % s, getlink=True)
    req(isinstance(lk, h5py.SoftLink), s + ' Mesh soft link')
    req(lk.path == '/Meshes/DEFAULT', s + ' Mesh link target')
    req('Nodal Coordinates' in f['Simulations/%s/Mesh' % s], s + ' link resolves')
x = f['Meshes/DEFAULT/Nodal Coordinates'][()]
exp = np.array([[i % 2, (i // 2) % 2, i // 4] for i in range(8)], dtype=float)
req(x.shape == (8, 3) and np.allclose(x, exp), 'coordinates')
req(int(f['Simulations/MAIN'].attrs['alpha']) == 7, 'sim attr')
p = f['Simulations/MAIN/Probes/probe1'][()]
req(np.allclose(p, [[0.5,1.25,2.5,3.75],[1.5,11.25,12.5,13.75],[2.5,21.25,22.5,23.75]]), 'probe1 data %r' % p)
a = f['Simulations/MAIN/Probes/probe1'].attrs['units']
a = a.decode() if isinstance(a, bytes) else str(a)
req(a.strip('\x00').strip() == 'K', 'probe1 attr')
p = f['Simulations/MAIN/Probes/probe2'][()]
req(np.allclose(p, [[-1, 42], [-2, 43]]), 'probe2 data %r' % p)
p = f['Simulations/SECOND/Probes/p'][()]
req(np.allclose(p, [[7, 8], [14, 16]]), 'SECOND probe data %r' % p)
for j in (1, 2, 3):
    g = f['Simulations/MAIN/Series Data/Series %d' % j]
    req(int(g.attrs['cycle']) == 10*j and int(g.attrs['sequence number']) == j, 'series attrs')
    req(abs(float(g.attrs['time']) - 0.25*j) < 1e-12, 'series time')
    req(np.allclose(g['Z_TEMP'][()], [100*j + i for i in range(1, 6)]), 'series data')
req('Series 4' not in f['Simulations/MAIN/Series Data'], 'extra series')
print("file checks OK")
EOF

echo PASS
exit 0
