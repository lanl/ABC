#!/bin/bash
# Hidden verifier: builds the Truchas library from $ABC_RUNNER_WORKSPACE (on a
# scratch copy with toolchain-compatibility shims for this 2018-era snapshot),
# then builds and runs a bespoke unit test of the bndry_func / bndry_face_func /
# bndry_face_group_builder modules on 1 and 4 MPI ranks.
set -euo pipefail
WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/src/truchas/CMakeLists.txt" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/src/truchas/CMakeLists.txt" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 OMPI_MCA_rmaps_base_oversubscribe=1

die() { echo "$1"; echo FAIL; exit 1; }

S="$SCRATCH/src"; B="$SCRATCH/build"; F="$SCRATCH/fake"; V="$SCRATCH/vtest"
mkdir -p "$S" "$B" "$F/lib" "$F/exoinc" "$F/swiglib" "$V"
rsync -a --exclude .git "$SRC/" "$S/" || die "copy failed"

# ---- toolchain compatibility shims (old snapshot vs. modern TPLs/gfortran) ----
cat > "$F/swig" <<EOF
#!/bin/sh
case "\$1" in
  -swiglib) echo $F/swiglib ;;
  -version) printf '\nSWIG Version 2.0.12\n' ;;
esac
exit 0
EOF
touch "$F/swiglib/swig.swg"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5.so "$F/lib/libhdf5.so"
ln -sf /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so "$F/lib/libhdf5_hl.so"
cat > "$F/h5pcc" <<EOF
#!/bin/sh
P=/opt/truchas-tpl
LIBS="-L$F/lib -lhdf5_hl -lhdf5 -Wl,-rpath,\$P/lib"
case "\$1" in
  -showconfig) cat \$P/lib/libhdf5.settings; exit \$? ;;
  -show) shift; echo "\$(/usr/bin/mpicc -showme) -I\$P/include \$* \$LIBS"; exit 0 ;;
esac
exec /usr/bin/mpicc -I\$P/include "\$@" \$LIBS
EOF
chmod +x "$F/swig" "$F/h5pcc"
printf '#include "/opt/truchas-tpl/include/exodusII.h"\n#undef EX_API_VERS_NODOT\n#define EX_API_VERS_NODOT 825\n' > "$F/exoinc/exodusII.h"
NUMPY_INC=$(python3 -c 'import numpy; print(numpy.get_include())' 2>/dev/null || echo /usr/include)
cat > "$S/config/linux-gcc.cmake" <<EOF
set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type")
set(CMAKE_Fortran_FLAGS "-ffree-line-length-none -fallow-invalid-boz -fallow-argument-mismatch -I/opt/truchas-tpl/lib" CACHE STRING "")
set(CMAKE_C_FLAGS "-DH5_USE_110_API -fcommon -Wno-implicit-function-declaration" CACHE STRING "")
set(SWIG_EXECUTABLE $F/swig CACHE FILEPATH "")
set(PYTHON_EXECUTABLE /usr/bin/python3 CACHE FILEPATH "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1.0 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR $NUMPY_INC CACHE PATH "")
set(NUMPY_INCLUDE_DIRS $NUMPY_INC CACHE PATH "")
set(NUMPY_VERSION 1.21 CACHE STRING "")
set(HDF5_C_COMPILER_EXECUTABLE $F/h5pcc CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_INCLUDE_DIR $F/exoinc CACHE PATH "")
EOF
sed -i 's/^\s*add_subdirectory(python)/#&/' "$S/src/CMakeLists.txt"
sed -i 's/^\s*add_subdirectory(test)/#&/' "$S/CMakeLists.txt"
D="$S/src/packages/danu/src"
sed -i -E 's/^ ?hid_t (danu_data_read_int|danu_data_read_strings|danu_data_read_strings2)\(/herr_t \1(/' "$D/dataset.c"
sed -i -E 's/^hid_t (danu_link_create_soft|danu_link_create_hard|danu_link_create_external)\(/herr_t \1(/' "$D/link.c"
sed -i -E 's/^hid_t mesh_create_coordinates\(/herr_t mesh_create_coordinates(/; s/^herr_t mesh_create_connectivity\(/hid_t mesh_create_connectivity(/' "$D/mesh.c"
python3 - "$S/src/truchas/distributed_mesh/mesh_manager.F90" <<'PYEOF'
import sys, re
p = sys.argv[1]; s = open(p).read()
if "any_mesh(smesh)" in s or "any_mesh(umesh)" in s:
    s = s.replace("call plist%set ('mesh', any_mesh(smesh))", "vbox__%mesh => smesh\n          call plist%set ('mesh', vbox__)")
    s = s.replace("call plist%set ('mesh', any_mesh(umesh))", "vbox__%mesh => umesh\n          call plist%set ('mesh', vbox__)")
    s = re.sub(r"(\n(\s*)type\(simpl_mesh\), pointer :: smesh\n)", r"\1\2type(any_mesh) :: vbox__\n", s, count=1)
    open(p, "w").write(s)
PYEOF

# ---- test mesh: 4x3x2 unit-cube hex mesh on [0,4]x[0,3]x[0,2] ----
cat > "$V/mkmesh.py" <<'PYEOF'
import sys
nx,ny,nz=4,3,2
def nid(i,j,k): return 1+i+(nx+1)*(j+(ny+1)*k)
X=[];Y=[];Z=[]
for k in range(nz+1):
  for j in range(ny+1):
    for i in range(nx+1):
      X.append(float(i));Y.append(float(j));Z.append(float(k))
conn=[];eid={}
for k in range(nz):
  for j in range(ny):
    for i in range(nx):
      conn.append([nid(i,j,k),nid(i+1,j,k),nid(i+1,j+1,k),nid(i,j+1,k),nid(i,j,k+1),nid(i+1,j,k+1),nid(i+1,j+1,k+1),nid(i,j+1,k+1)])
      eid[(i,j,k)]=len(conn)
E=lambda i,j,k: eid[(i,j,k)]
ss={}
ss[1]=[(E(0,j,k),4) for k in range(nz) for j in range(ny)]
ss[2]=[(E(nx-1,j,k),2) for k in range(nz) for j in range(ny)]
ss[3]=[(E(i,0,k),1) for k in range(nz) for i in range(nx)]+[(E(i,ny-1,k),3) for k in range(nz) for i in range(nx)]
ss[4]=[(E(1,j,k),2) for k in range(nz) for j in range(ny)]
ss[5]=[(E(i,j,0),5) for j in range(ny) for i in range(nx)]
ss[6]=[(E(i,j,nz-1),6) for j in range(ny) for i in range(nx)]+[(E(0,j,0),4) for j in range(ny)]
ss[7]=[(E(nx-1,j,0),2) for j in range(ny)]+[(E(2,j,0),2) for j in range(ny)]
ids=sorted(ss)
o=[]
o.append("netcdf mesh {\ndimensions:\n len_string = 33 ;\n len_line = 81 ;\n four = 4 ;\n time_step = UNLIMITED ;")
o.append(" num_dim = 3 ;\n num_nodes = %d ;\n num_elem = %d ;\n num_el_blk = 1 ;\n num_side_sets = %d ;"%(len(X),len(conn),len(ids)))
for n,s in enumerate(ids,1): o.append(" num_side_ss%d = %d ;"%(n,len(ss[s])))
o.append(" num_el_in_blk1 = %d ;\n num_nod_per_el1 = 8 ;"%len(conn))
o.append("variables:\n double time_whole(time_step) ;\n int eb_status(num_el_blk) ;\n int eb_prop1(num_el_blk) ;\n  eb_prop1:name = \"ID\" ;")
o.append(" int ss_status(num_side_sets) ;\n int ss_prop1(num_side_sets) ;\n  ss_prop1:name = \"ID\" ;")
for n in range(1,len(ids)+1): o.append(" int elem_ss%d(num_side_ss%d) ;\n int side_ss%d(num_side_ss%d) ;"%(n,n,n,n))
o.append(" int connect1(num_el_in_blk1, num_nod_per_el1) ;\n  connect1:elem_type = \"HEX8\" ;")
o.append(" double coord(num_dim, num_nodes) ;\n char coor_names(num_dim, len_string) ;")
o.append("// global attributes:\n :api_version = 4.98f ;\n :version = 4.98f ;\n :floating_point_word_size = 8 ;\n :file_size = 0 ;\n :title = \"verify mesh\" ;")
o.append("data:\n eb_status = 1 ;\n eb_prop1 = 1 ;")
o.append(" ss_status = %s ;\n ss_prop1 = %s ;"%(", ".join("1" for _ in ids),", ".join(str(s) for s in ids)))
for n,s in enumerate(ids,1):
  o.append(" elem_ss%d = %s ;\n side_ss%d = %s ;"%(n,", ".join(str(e) for e,_ in ss[s]),n,", ".join(str(f) for _,f in ss[s])))
o.append(" connect1 = %s ;"%", ".join(str(v) for c in conn for v in c))
o.append(" coord = %s ;"%", ".join(repr(v) for v in X+Y+Z))
o.append(" coor_names = \"x\", \"y\", \"z\" ;\n}")
open(sys.argv[1],"w").write("\n".join(o)+"\n")
PYEOF
python3 "$V/mkmesh.py" "$V/mesh.cdl" || die "mesh generation failed"
/opt/truchas-tpl/bin/ncgen -b -o "$V/vmesh.gen" "$V/mesh.cdl" || die "ncgen failed"

cat > "$V/verify_bndry_test.F90" <<'F90EOF'
module vbt_funcs
  use kinds, only: r8
  use scalar_func_class
  implicit none
  private
  type, extends(scalar_func), public :: lin_tx_func
  contains
    procedure :: eval => lin_eval
  end type
  public :: fexact
contains
  pure function fexact(t, x) result(f)
    real(r8), intent(in) :: t, x(3)
    real(r8) :: f
    f = 1.5_r8 + 2.0_r8*t + 0.25_r8*x(1) - 3.0_r8*x(2) + 7.0_r8*x(3) + t*x(1)*x(3)
  end function
  function lin_eval(this, x) result(fx)
    class(lin_tx_func), intent(in) :: this
    real(r8), intent(in) :: x(:)
    real(r8) :: fx
    if (size(x) /= 4) then
      fx = huge(1.0_r8)
    else
      fx = fexact(x(1), x(2:4))
    end if
  end function
end module vbt_funcs

program verify_bndry_test

  use,intrinsic :: iso_fortran_env, only: output_unit
  use kinds, only: r8
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH, pgslib_finalize
  use parallel_util_module, only: parallel_init
  use parallel_communication
  use truchas_env, only: prefix
  use truchas_logging_services
  use parameter_list_type
  use mesh_manager
  use unstr_mesh_type
  use bitfield_type
  use scalar_func_class
  use const_scalar_func_type
  use bndry_func_class
  use bndry_face_func_type
  use bndry_face_group_builder_type
  use vbt_funcs
  implicit none

  character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  integer :: nfail = 0
  character(256) :: arg
  type(unstr_mesh), pointer :: mesh
  type(parameter_list) :: plist
  type(parameter_list), pointer :: params

  call parallel_init(argv)
  call init_parallel_communication
  prefix = 'run'
  call TLS_initialize
  call TLS_set_verbosity(TLS_VERB_SILENT)

  call get_command_argument(1, arg)
  params => plist%sublist('vmesh')
  call params%set('mesh-file', trim(arg))
  call init_mesh_manager(plist)
  mesh => unstr_mesh_ptr('vmesh')
  if (.not.associated(mesh)) then
    call fail('mesh not created')
  else
    call test_builder
    call test_builder_union
    call test_func
    call test_func_empty
  end if

  if (is_IOP) then
    if (nfail == 0) then
      write(output_unit,'(a)') 'VERIFY-RESULT: OK'
    else
      write(output_unit,'(a,i0)') 'VERIFY-RESULT: FAILURES=', nfail
    end if
  end if
  call pgslib_finalize
  if (nfail /= 0) call exit(1)

contains

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    if (is_IOP) write(output_unit,'(2a)') 'CHECK FAILED: ', msg
  end subroutine

  subroutine check(cond, msg)
    logical, intent(in) :: cond
    character(*), intent(in) :: msg
    if (.not.global_all(cond)) call fail(msg)
  end subroutine

  function setmask(ids) result(mask)
    integer, intent(in) :: ids(:)
    logical, allocatable :: mask(:)
    type(bitfield) :: bm
    integer :: stat
    character(:), allocatable :: errmsg
    call mesh%get_face_set_bitmask(ids, bm, stat, errmsg)
    if (stat /= 0) call fail('internal: bad set id')
    mask = (popcnt(iand(bm, mesh%face_set_mask)) /= 0)
  end function

  !! Group consisting of faces INDEX(lo:hi) must be exactly the on-process
  !! faces of MASK, with any off-process faces also in MASK; no duplicates.
  logical function group_ok(index, mask) result(ok)
    integer, intent(in) :: index(:)
    logical, intent(in) :: mask(:)
    integer :: j
    integer, allocatable :: hits(:)
    allocate(hits(mesh%nface))
    hits = 0
    ok = .true.
    do j = 1, size(index)
      if (index(j) < 1 .or. index(j) > mesh%nface) then
        ok = .false.
        return
      end if
      hits(index(j)) = hits(index(j)) + 1
    end do
    if (any(hits > 1)) ok = .false.
    if (any(hits > 0 .and. .not.mask)) ok = .false.
    if (any(mask(:mesh%nface_onP) .neqv. (hits(:mesh%nface_onP) > 0))) ok = .false.
  end function

  integer function nonp(index)
    integer, intent(in) :: index(:)
    nonp = global_sum(count(index <= mesh%nface_onP))
  end function

  subroutine centroid(j, xc)
    integer, intent(in) :: j
    real(r8), intent(out) :: xc(3)
    associate (fn => mesh%fnode(mesh%xfnode(j):mesh%xfnode(j+1)-1))
      xc = sum(mesh%x(:,fn),dim=2) / size(fn)
    end associate
  end subroutine

  subroutine test_builder
    type(bndry_face_group_builder) :: b
    integer :: stat, ngroup
    integer, allocatable :: xgroup(:), index(:)
    character(:), allocatable :: errmsg

    call b%init(mesh)
    call b%add_face_group([1], stat, errmsg)
    call check(stat == 0, 'builder: add [1] should succeed')
    call b%add_face_group([2,5], stat, errmsg)
    call check(stat == 0, 'builder: add [2,5] should succeed')
    call b%add_face_group([6], stat, errmsg)
    call check(stat == 1, 'builder: add [6] overlapping group 1 should give STAT=1 on all ranks')
    call b%add_face_group([4], stat, errmsg)
    call check(stat == 2, 'builder: add [4] (interior faces) should give STAT=2 on all ranks')
    call b%add_face_group([99], stat, errmsg)
    call check(stat /= 0, 'builder: unknown face set id should give nonzero STAT')
    call b%add_face_group([3], stat, errmsg)
    call check(stat == 0, 'builder: add [3] after failures should succeed')
    call b%add_face_group([5], stat, errmsg)
    call check(stat == 1, 'builder: add [5] overlapping group 2 should give STAT=1')

    call b%get_face_groups(ngroup, xgroup, index)
    call check(ngroup == 3, 'builder: NGROUP should be 3')
    if (ngroup /= 3) return
    call check(size(xgroup) == 4, 'builder: size(XGROUP) should be NGROUP+1')
    if (size(xgroup) /= 4) return
    call check(xgroup(1) == 1, 'builder: XGROUP(1) should be 1')
    call check(all(xgroup(2:) >= xgroup(:3)), 'builder: XGROUP not monotone')
    call check(size(index) == xgroup(4)-1, 'builder: size(INDEX) should be XGROUP(NGROUP+1)-1')
    if (.not.global_all(size(index) == xgroup(4)-1 .and. all(xgroup(2:) >= xgroup(:3)) .and. xgroup(1)==1)) return
    call check(group_ok(index(xgroup(1):xgroup(2)-1), setmask([1])), 'builder: group 1 face membership')
    call check(group_ok(index(xgroup(2):xgroup(3)-1), setmask([2,5])), 'builder: group 2 face membership')
    call check(group_ok(index(xgroup(3):xgroup(4)-1), setmask([3])), 'builder: group 3 face membership')
    call check(nonp(index(xgroup(1):xgroup(2)-1)) == 6, 'builder: group 1 global size')
    call check(nonp(index(xgroup(2):xgroup(3)-1)) == 18, 'builder: group 2 global size')
    call check(nonp(index(xgroup(3):xgroup(4)-1)) == 16, 'builder: group 3 global size')
  end subroutine

  subroutine test_builder_union
    type(bndry_face_group_builder) :: b
    integer :: stat, ngroup
    integer, allocatable :: xgroup(:), index(:)
    character(:), allocatable :: errmsg
    call b%init(mesh)
    call b%add_face_group([6,1], stat, errmsg)
    call check(stat == 0, 'builder2: add [6,1] (sets overlap each other) should succeed')
    call b%add_face_group([4,2], stat, errmsg)
    call check(stat == 2, 'builder2: add [4,2] should give STAT=2')
    call b%get_face_groups(ngroup, xgroup, index)
    call check(ngroup == 1, 'builder2: NGROUP should be 1')
    if (ngroup /= 1 .or. size(xgroup) /= 2) return
    if (.not.global_all(size(index) == xgroup(2)-1 .and. xgroup(1) == 1)) then
      call fail('builder2: XGROUP/INDEX layout')
      return
    end if
    call check(group_ok(index, setmask([1,6])), 'builder2: group 1 face membership (union)')
    call check(nonp(index) == 18, 'builder2: group 1 global size')
  end subroutine

  subroutine check_values(bf, t, what)
    class(bndry_func), intent(inout) :: bf
    real(r8), intent(in) :: t
    character(*), intent(in) :: what
    logical, allocatable :: m1(:), m25(:)
    integer :: j, f
    real(r8) :: xc(3), ref
    logical :: ok
    call bf%compute(t)
    m1 = setmask([1]); m25 = setmask([2,5])
    ok = allocated(bf%index) .and. allocated(bf%value)
    if (ok) ok = (size(bf%index) == size(bf%value))
    if (ok) then
      do j = 1, size(bf%index)
        f = bf%index(j)
        if (f < 1 .or. f > mesh%nface) then
          ok = .false.; exit
        end if
        if (m1(f)) then
          ref = 3.5_r8
        else if (m25(f)) then
          call centroid(f, xc)
          ref = fexact(t, xc)
        else
          ok = .false.; exit
        end if
        if (abs(bf%value(j) - ref) > 1.0e-10_r8*max(1.0_r8,abs(ref))) then
          ok = .false.; exit
        end if
      end do
    end if
    call check(ok, 'func: VALUE incorrect after COMPUTE ' // what)
  end subroutine

  subroutine test_func
    class(bndry_func), allocatable :: bf
    class(scalar_func), allocatable :: f
    integer :: stat
    character(:), allocatable :: errmsg
    logical :: ok
    logical, allocatable :: m(:)

    allocate(bndry_face_func :: bf)
    select type (bf)
    type is (bndry_face_func)
      call bf%init(mesh)
      allocate(f, source=const_scalar_func(3.5_r8))
      call bf%add(f, [1], stat, errmsg)
      call check(stat == 0, 'func: add const on [1] should succeed')
      call check(.not.allocated(f), 'func: F should be returned unallocated after successful ADD')
      if (allocated(f)) deallocate(f)
      allocate(f, source=const_scalar_func(-1.0_r8))
      call bf%add(f, [6], stat, errmsg)
      call check(stat == 1, 'func: add on [6] overlapping should give STAT=1')
      if (allocated(f)) deallocate(f)
      allocate(f, source=const_scalar_func(-2.0_r8))
      call bf%add(f, [4], stat, errmsg)
      call check(stat == 2, 'func: add on interior set [4] should give STAT=2')
      if (allocated(f)) deallocate(f)
      allocate(f, source=const_scalar_func(-3.0_r8))
      call bf%add(f, [42], stat, errmsg)
      call check(stat /= 0, 'func: unknown face set id should give nonzero STAT')
      if (allocated(f)) deallocate(f)
      allocate(lin_tx_func :: f)
      call bf%add(f, [5,2], stat, errmsg)
      call check(stat == 0, 'func: add lin on [5,2] should succeed')
      if (allocated(f)) deallocate(f)
      call bf%add_complete
    end select

    ok = allocated(bf%index)
    call check(ok, 'func: INDEX not allocated after ADD_COMPLETE')
    if (.not.global_all(ok)) return
    m = setmask([1,2,5])
    call check(group_ok(bf%index, m), 'func: INDEX face membership')
    call check(nonp(bf%index) == 24, 'func: INDEX global size')

    call check_values(bf, 0.0_r8, 't=0')
    call check_values(bf, 2.0_r8, 't=2')
    call check_values(bf, 2.0_r8, 't=2 (repeat)')
    call check_values(bf, 0.5_r8, 't=0.5')
    call check_values(bf, -1.25_r8, 't=-1.25')
  end subroutine

  subroutine test_func_empty
    type(bndry_face_func) :: bf
    call bf%init(mesh)
    call bf%add_complete
    call check(allocated(bf%index) .and. allocated(bf%value), 'empty func: INDEX/VALUE should be allocated')
    if (.not.global_all(allocated(bf%index) .and. allocated(bf%value))) return
    call check(size(bf%index) == 0 .and. size(bf%value) == 0, 'empty func: INDEX/VALUE should be empty')
    call bf%compute(1.0_r8)
  end subroutine

end program verify_bndry_test
F90EOF

cat > "$V/CMakeLists.txt" <<EOF
project(VerifyBndryTest Fortran)
unset(CMAKE_Fortran_MODULE_DIRECTORY)
include_directories(\${Truchas_MODULE_DIR})
include_directories(\${PGSLib_MODULE_DIR})
include_directories(\${Danu_Fortran_MODULE_DIR})
include_directories(\${TruchasExe_SOURCE_DIR}/utilities)
add_executable(verify_bndry_test verify_bndry_test.F90)
target_link_libraries(verify_bndry_test truchas \${Truchas_LINK_LIBS})
foreach(np 1 4)
  add_test(NAME verify_bndry_test-\${np}p COMMAND \${MPIEXEC} \${MPIEXEC_NUMPROC_FLAG} \${np} \$<TARGET_FILE:verify_bndry_test> $V/vmesh.gen)
  set_tests_properties(verify_bndry_test-\${np}p PROPERTIES PROCESSORS \${np} PASS_REGULAR_EXPRESSION "VERIFY-RESULT: OK" TIMEOUT 300)
endforeach()
EOF
printf '\nadd_subdirectory(%s ${CMAKE_BINARY_DIR}/verify_bndry_test)\n' "$V" >> "$S/src/truchas/CMakeLists.txt"

export TRUCHAS_SOURCE_DIR="$S" TRUCHAS_BUILD_DIR="$B" TRUCHAS_INSTALL_DIR="$SCRATCH/install"
echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; die "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh --target pgslib_fe > "$SCRATCH/build0.log" 2>&1 || { tail -40 "$SCRATCH/build0.log"; die "pgslib build failed"; }
if ! /opt/truchas-tools/build-truchas.sh --target verify_bndry_test > "$SCRATCH/build.log" 2>&1; then
  grep -E "FAILED|Error|error:" -A4 "$SCRATCH/build.log" | head -60
  die "build of truchas library / verification test failed"
fi
echo "== test"
set +e
TEST_JOBS=1 /opt/truchas-tools/test-truchas.sh -R '^verify_bndry_test-' > "$SCRATCH/test.log" 2>&1
rc=$?
set -e
grep -E "CHECK FAILED|VERIFY-RESULT|Passed|Failed|tests passed" "$SCRATCH/test.log" || true
[[ $rc -eq 0 ]] || { tail -60 "$SCRATCH/test.log"; die "verification tests failed"; }
grep -q "100% tests passed, 0 tests failed out of 2" "$SCRATCH/test.log" || die "expected exactly 2 passing tests"
echo PASS
