#!/bin/bash
# Hidden verifier: nearest_cell / nearest_node type-bound functions on unstr_mesh.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the Truchas source root inside the workspace.
if [[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]]; then
  ROOT="$SRC"
elif [[ -f "$SRC/truchas/CMakeLists.txt" && -d "$SRC/truchas/src/truchas" ]]; then
  ROOT="$SRC/truchas"
else
  fail "cannot locate Truchas source tree under $SRC"
fi

UMT="$ROOT/src/truchas/distributed_mesh/unstr_mesh_type.F90"
[[ -f "$UMT" ]] || fail "missing unstr_mesh_type.F90"

# Private copy of the tree so environment-compatibility tweaks never touch the workspace.
WSRC="$SCRATCH/src"
mkdir -p "$WSRC"
rsync -a --exclude /.git --exclude '/build*/' --exclude '/install*/' "$ROOT/" "$WSRC/" || fail "copy failed"

# The 2019-era tree predates the container's TPL stack; adapt the build files of the copy.
cp "$WSRC/config/gcc-opt.cmake" "$WSRC/config/linux-gcc.cmake" 2>/dev/null || \
  printf 'set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none" CACHE STRING "")\n' > "$WSRC/config/linux-gcc.cmake"
python3 - "$WSRC" <<'PYEOF' || fail "could not adapt build configuration"
import re, sys, os
root = sys.argv[1]
p = os.path.join(root, 'CMakeLists.txt')
s = open(p).read()
s = re.sub(r'^\s*find_python_package\((scipy|h5py)[^)]*\)\s*$', '', s, flags=re.M)
s = re.sub(r'find_package\(HDF5 [^)]*\)',
  'set(HDF5_FOUND True)\nset(HDF5_IS_PARALLEL True)\nset(HDF5_VERSION 1.14.4)\n'
  'set(HDF5_INCLUDE_DIRS ${TRUCHAS_TPL_DIR}/include)\n'
  'set(HDF5_C_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so)\n'
  'set(HDF5_LIBRARIES ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5_hl.so ${TRUCHAS_TPL_DIR}/lib/libtruchas-hdf5.so)', s)
s = re.sub(r'find_package\(Exodus "?[0-9]*"?\)', 'find_package(Exodus)', s)
open(p, 'w').write(s)
p = os.path.join(root, 'cmake', 'Modules', 'FindExodus.cmake')
if os.path.exists(p):
    s = open(p).read()
    s = s.replace('find_library(EXODUS_LIBRARY exoIIv2c)', 'find_library(EXODUS_LIBRARY NAMES exoIIv2c exodus)')
    s = re.sub(r'search_header_file\(\$\{exodusii_h\} "EX_API_VERS_NODOT" EXODUS_VERSION\)', 'set(EXODUS_VERSION 800)', s)
    open(p, 'w').write(s)
PYEOF

export TRUCHAS_SOURCE_DIR="$WSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -30 "$SCRATCH/configure.log"; fail "configure failed"; }

# Some unrelated library sources do not compile with this toolchain; keep going and
# use the objects that do build (the distributed-mesh stack does).
/opt/truchas-tools/build-truchas.sh --target truchas -- -k 0 > "$SCRATCH/build.log" 2>&1 || true

B="$TRUCHAS_BUILD_DIR"
OBJDIR="$B/src/truchas/CMakeFiles/truchas.dir"
for o in unstr_mesh_type unstr_mesh_factory parallel_communication index_partitioning truchas_logging_services parallel_util_module; do
  if [[ ! -f "$OBJDIR/$o.f90.o" ]]; then
    grep -n "unstr_mesh_type" -A25 "$SCRATCH/build.log" | grep -i -B2 -A6 "error" | head -60
    fail "required object $o did not build"
  fi
done
[[ -f "$B/modules/unstr_mesh_type.mod" && -f "$B/modules/unstr_mesh_factory.mod" ]] || fail "mesh modules missing"

PGS_FE="$(find "$B/src/packages/pgslib" -name 'libpgslib_fe.so' | head -1)"
PGS_PAR="$(find "$B/src/packages/pgslib" -name 'libpgslib-par.so' | head -1)"
CHACO="$(find "$B/src/packages/chaco" -name 'libchaco.so' | head -1)"
TIO="$(find "$B/src/truchas/truchasio" -name 'libtruchas_io.so' | head -1)"
for l in "$PGS_FE" "$PGS_PAR" "$CHACO" "$TIO"; do [[ -n "$l" && -f "$l" ]] || fail "support library missing"; done

T="$SCRATCH/test"
mkdir -p "$T"
cd "$T"
find "$OBJDIR" -name '*.o' -print0 | xargs -0 ar rcs libpartial.a || fail "archive failed"

cat > test_nearest.F90 <<'FEOF'
program test_nearest
  use kinds, only: r8
  use parallel_util_module, only: parallel_init
  use parallel_communication
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH
  use truchas_env, only: prefix
  use truchas_logging_services
  use parameter_list_type
  use unstr_mesh_factory
  implicit none

  character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  character(1024) :: mfile, arg
  type(parameter_list) :: params
  type(unstr_mesh), pointer :: mesh
  integer :: stat, nfail, kind, i, j, n, npt
  character(:), allocatable :: errmsg
  real(r8), allocatable :: gx(:,:), pts(:,:)
  real(r8), allocatable :: gc(:,:)
  real(r8) :: h
  logical, allocatable :: exact(:)

  call parallel_init(argv)
  call init_parallel_communication
  prefix = 'nearest'
  call TLS_initialize
  call TLS_set_verbosity(TLS_VERB_SILENT)

  call get_command_argument(1, mfile)
  call get_command_argument(2, arg)
  read(arg,*) kind
  call params%set('mesh-file', trim(mfile))
  call params%set('partitioner', 'block')
  mesh => new_unstr_mesh(params, stat, errmsg)
  if (stat /= 0) then
    if (is_IOP) print *, 'mesh error: ', errmsg
    call halt_parallel_communication
    stop 2
  end if

  call mesh%get_global_x_array(gx)
  block
    real(r8), allocatable :: lc(:,:)
    integer :: jj, ng
    allocate(lc(3,mesh%ncell_onP))
    do jj = 1, mesh%ncell_onP
      associate(cn => mesh%cnode(mesh%xcnode(jj):mesh%xcnode(jj+1)-1))
        lc(:,jj) = sum(mesh%x(:,cn),dim=2)/size(cn)
      end associate
    end do
    ng = mesh%cell_ip%global_size()
    allocate(gc(3,merge(ng,0,is_IOP)))
    call collate(gc, lc)
  end block

  !! Query points
  if (kind == 1) then
    h = 0.03125_r8
    npt = 14
    allocate(pts(3,npt))
    pts(:,1) = [0.0_r8, 0.0_r8, -0.015625_r8]
    pts(:,2) = [0.5_r8, 0.5_r8, 0.015625_r8]
    pts(:,3) = [17*h+0.01_r8, 9*h-0.004_r8, 0.003_r8]
    pts(:,4) = [10.5_r8*h, 20.5_r8*h, 0.0_r8]
    pts(:,5) = [3*h, 7*h, 0.0_r8]
    pts(:,6) = [0.5_r8, 0.5_r8, 0.0_r8]
    pts(:,7) = [-5.0_r8, 0.3_r8, 0.0_r8]
    pts(:,8) = [2.0_r8, 2.0_r8, 1.0_r8]
    pts(:,9) = [0.2_r8, 0.7_r8, 0.0_r8]
    pts(:,10) = [31.5_r8*h, 0.5_r8*h, 0.0_r8]
    pts(:,11) = [0.123_r8, 0.877_r8, -0.01_r8]
    pts(:,12) = [1.0_r8, 1.0_r8, 0.0_r8]
    pts(:,13) = [0.0_r8, 1.0_r8, 0.5_r8]
    pts(:,14) = [24*h, 0.0_r8, 0.0_r8]
    allocate(exact(npt))
    exact = .true.
    exact([3,7,9,11]) = .false.
  else
    npt = 40
    allocate(pts(3,npt))
    do i = 1, npt
      do j = 1, 3
        pts(j,i) = -0.1_r8 + 1.2_r8*modulo(0.6180339887_r8*(3*i+j) + 0.1414213562_r8*i*j, 1.0_r8)
      end do
    end do
    allocate(exact(npt))
    exact = .false.
  end if

  nfail = 0
  do i = 1, npt
    call check_node(pts(:,i), exact(i))
    call check_cell(pts(:,i), exact(i))
  end do

  call broadcast(nfail)
  if (is_IOP) then
    if (nfail == 0) then
      print *, 'NEAREST_TEST_OK'
    else
      print *, 'NEAREST_TEST_FAILURES', nfail
    end if
  end if
  call halt_parallel_communication

contains

  subroutine check_node(p, tie)
    real(r8), intent(in) :: p(:)
    logical, intent(in) :: tie
    integer :: r, g, nnz, expect, k, rr(nPE), gg(nPE)
    real(r8) :: d, dmin, dsel
    logical :: bad
    r = mesh%nearest_node(p)
    bad = (r < 0 .or. r > mesh%nnode_onP)
    g = 0
    if (r >= 1 .and. r <= mesh%nnode_onP) g = mesh%node_ip%global_index(r)
    call collate(rr, r)
    call collate(gg, g)
    if (global_any(bad)) then
      if (is_IOP) print *, 'node: invalid local index', rr
      nfail = nfail + 1
      return
    end if
    if (is_IOP) then
      nnz = count(rr /= 0)
      dmin = huge(dmin); expect = 0
      do k = 1, size(gx,2)
        d = norm2(gx(:,k)-p)
        if (d < dmin) then
          dmin = d; expect = k
        end if
      end do
      if (nnz /= 1) then
        print *, 'node: expected exactly one nonzero result, got', rr, ' point', p
        nfail = nfail + 1
      else
        g = maxval(gg)
        dsel = norm2(gx(:,g)-p)
        if (tie) then
          if (g /= expect) then
            print *, 'node: wrong node', g, ' expected', expect, ' point', p
            nfail = nfail + 1
          end if
        else if (dsel > dmin*(1+1e-12_r8)) then
          print *, 'node: wrong node', g, ' expected', expect, ' point', p
          nfail = nfail + 1
        end if
      end if
    end if
  end subroutine

  subroutine check_cell(p, tie)
    real(r8), intent(in) :: p(:)
    logical, intent(in) :: tie
    integer :: r, g, nnz, expect, k, rr(nPE), gg(nPE)
    real(r8) :: d, dmin, dsel
    logical :: bad
    r = mesh%nearest_cell(p)
    bad = (r < 0 .or. r > mesh%ncell_onP)
    g = 0
    if (r >= 1 .and. r <= mesh%ncell_onP) g = mesh%cell_ip%global_index(r)
    call collate(rr, r)
    call collate(gg, g)
    if (global_any(bad)) then
      if (is_IOP) print *, 'cell: invalid local index', rr
      nfail = nfail + 1
      return
    end if
    if (is_IOP) then
      nnz = count(rr /= 0)
      dmin = huge(dmin); expect = 0
      do k = 1, size(gc,2)
        d = norm2(gc(:,k)-p)
        if (d < dmin) then
          dmin = d; expect = k
        end if
      end do
      if (nnz /= 1) then
        print *, 'cell: expected exactly one nonzero result, got', rr, ' point', p
        nfail = nfail + 1
      else
        g = maxval(gg)
        dsel = norm2(gc(:,g)-p)
        if (tie) then
          if (g /= expect) then
            print *, 'cell: wrong cell', g, ' expected', expect, ' point', p
            nfail = nfail + 1
          end if
        else if (dsel > dmin*(1+1e-12_r8) + 1e-14_r8) then
          print *, 'cell: wrong cell', g, ' expected', expect, ' point', p
          nfail = nfail + 1
        end if
      end if
    end if
  end subroutine



end program
FEOF

export OMPI_FC="${OMPI_FC:-gfortran-11}"
RP=""
for l in "$PGS_FE" "$PGS_PAR" "$CHACO" "$TIO"; do RP="$RP -Wl,-rpath,$(dirname "$l")"; done
mpifort -ffree-line-length-none -O1 -I"$B/modules" -I"$B/src/packages/pgslib/include" -I"$TRUCHAS_TPL_DIR/lib" \
  test_nearest.F90 -o test_nearest \
  -Wl,--start-group libpartial.a "$PGS_FE" "$PGS_PAR" "$CHACO" "$TIO" -Wl,--end-group \
  -L"$TRUCHAS_TPL_DIR/lib" -Wl,-rpath,"$TRUCHAS_TPL_DIR/lib" $RP \
  -lpetaca -lexodus -lnetcdf -lHYPRE -llapack -lblas -ldl > compile.log 2>&1
if [[ ! -x test_nearest ]]; then
  grep -v -i "warning" compile.log | head -40
  fail "test program using mesh%nearest_node / mesh%nearest_cell did not compile/link"
fi

MESH1="$WSRC/src/truchas/flow/Test/square-32x32.g"
MESH2="$WSRC/test/3d-ss-hc-linear-mixed/cube-mixed.g"
[[ -f "$MESH1" && -f "$MESH2" ]] || fail "test meshes missing"

MPIFLAGS="--oversubscribe"
[[ "$(id -u)" == "0" ]] && MPIFLAGS="$MPIFLAGS --allow-run-as-root"
export OMPI_MCA_rmaps_base_oversubscribe=1

status=0
for np in 1 2 3 4; do
  for spec in "$MESH1 1" "$MESH2 2"; do
    set -- $spec
    rm -f PGSLib-err.* nearest.log
    out="$(timeout 300 mpirun $MPIFLAGS -np $np ./test_nearest "$1" "$2" 2>&1)"
    if grep -q "NEAREST_TEST_OK" <<<"$out"; then
      echo "ok: np=$np mesh=$(basename "$1")"
    else
      echo "FAILED: np=$np mesh=$(basename "$1")"
      grep -v -i "exodus\|build process" <<<"$out" | head -40
      status=1
    fi
  done
done

[[ $status -eq 0 ]] || fail "nearest_node/nearest_cell behaviour incorrect"
echo PASS
exit 0
