#!/bin/bash
# Hidden verifier: THERMAL_SOURCE cell-set sources as functions of (t,x,y,z,T).
set -euo pipefail

WS="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$WS/CMakeLists.txt" && -d "$WS/src/truchas" ]]; then
  SRC="$WS"
elif [[ -f "$WS/truchas/CMakeLists.txt" && -d "$WS/truchas/src/truchas" ]]; then
  SRC="$WS/truchas"
else
  echo "cannot locate Truchas source tree under $WS"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
TPL0="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
if [[ -f "$TPL0/.abc-runner-compat-v1" ]]; then
  TPL="$TPL0"
else
  # TPL prefix lacks the compatibility libraries; build a private overlay.
  echo "== building private TPL compatibility overlay"
  TPL="$SCRATCH/tpl"
  mkdir -p "$TPL/lib" "$SCRATCH/tplw/chaco"
  for d in "$TPL0"/*; do
    b=$(basename "$d"); [[ $b == lib ]] && continue
    ln -sfn "$d" "$TPL/$b"
  done
  for f in "$TPL0"/lib/*; do ln -sfn "$f" "$TPL/lib/$(basename "$f")"; done
  CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  PETACA_SRC=/opt/build/truchas-tpl/petaca/src/petaca
  ( cd "$CHACO_SRC"
    find . -name '*.c' ! -path './main/main.c' | while read -r f; do
      gcc-11 -O2 -fPIC -w -Imain -Iutil -c "$f" -o "$SCRATCH/tplw/chaco/$(echo "$f" | tr '/.' '__').o"
    done )
  printf '%s\n' 'int HYPRE_Initialize(void);' \
    '__attribute__((constructor)) static void abcrunner_hypre_init(void) { HYPRE_Initialize(); }' > "$SCRATCH/tplw/hinit.c"
  gcc-11 -O2 -fPIC -c "$SCRATCH/tplw/hinit.c" -o "$SCRATCH/tplw/chaco/zz_hinit.o"
  gcc-11 -shared -o "$TPL/lib/libchaco.so" "$SCRATCH"/tplw/chaco/*.o -Wl,--no-as-needed \
    -L"$TPL0/lib" -lHYPRE -Wl,-rpath,"$TPL0/lib" -lm
  cp -r "$PETACA_SRC" "$SCRATCH/tplw/petaca"
  P="$SCRATCH/tplw/petaca/src/parameter_list_type.F90"
  sed -i 's/stat, errmsg, default)/default, stat, errmsg)/' "$P"
  sed -i 's/^    procedure :: path$/    procedure :: path\n    procedure :: name => path/; s/^    procedure :: set_path$/    procedure :: set_path\n    procedure :: set_name => set_path/' "$P"
  cmake -S "$SCRATCH/tplw/petaca" -B "$SCRATCH/tplw/pb" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
    -DYAJL_INCLUDE_DIR="$TPL0/include" -DYAJL_LIBRARY="$TPL0/lib/libyajl.so" \
    -DCMAKE_INSTALL_PREFIX="$SCRATCH/tplw/pi" -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF > "$SCRATCH/petaca.log" 2>&1 \
    || fail "petaca configure failed"
  cmake --build "$SCRATCH/tplw/pb" --parallel >> "$SCRATCH/petaca.log" 2>&1 || fail "petaca build failed"
  cmake --install "$SCRATCH/tplw/pb" >> "$SCRATCH/petaca.log" 2>&1 || fail "petaca install failed"
  for f in "$SCRATCH"/tplw/pi/lib/*; do rm -f "$TPL/lib/$(basename "$f")"; cp "$f" "$TPL/lib/"; done
fi
export TRUCHAS_TPL_DIR="$TPL"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -n 40 "$SCRATCH/configure.log"; fail "configure failed"; }

echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A12 -E "FAILED|Error" "$SCRATCH/build.log" | head -n 80; fail "build failed"; }

B="$TRUCHAS_BUILD_DIR"
[[ -f "$B/src/truchas/libtruchas.so" ]] || fail "libtruchas.so not built"
[[ -f "$B/modules/scalar_cell_func2_type.mod" ]] || fail "scalar_cell_func2_type module not built"

mkdir -p "$SCRATCH/ut"
cd "$SCRATCH/ut"

base64 -d > mesh.gen.gz <<'B64EOF'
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
B64EOF
gunzip -f mesh.gen.gz

cat > ut.F90 <<'F90EOF'
program verify_scf2
  use,intrinsic :: iso_fortran_env, only: r8 => real64, error_unit
  use parallel_communication
  use truchas_env, only: prefix
  use truchas_logging_services
  use parameter_list_type
  use mesh_manager
  use unstr_mesh_type
  use scalar_func_class
  use scalar_func_factories
  use scalar_cell_func2_type
  implicit none
  type(parameter_list) :: plist
  type(parameter_list), pointer :: p
  type(unstr_mesh), pointer :: mesh
  type(scalar_cell_func2) :: sa, sb
  class(scalar_func), allocatable :: f
  real(r8), allocatable :: xc(:,:), T1(:), T2(:)
  real(r8) :: c1(7), c2(1)
  integer :: e1(5,7), e2(5,1)
  integer :: stat, j, nfail
  logical, allocatable :: in1(:), in2(:)
  character(:), allocatable :: errmsg
  character(256) :: meshfile

  call init_parallel_communication
  prefix = 'run'
  call TLS_initialize
  call get_command_argument(1, meshfile)
  p => plist%sublist('m')
  call p%set('mesh-file', trim(meshfile))
  call init_mesh_manager(plist)
  mesh => unstr_mesh_ptr('m')
  if (.not.associated(mesh)) error stop 'no mesh'

  allocate(xc(3,mesh%ncell), T1(mesh%ncell), T2(mesh%ncell), in1(mesh%ncell), in2(mesh%ncell))
  do j = 1, mesh%ncell
    associate (cn => mesh%cnode(mesh%xcnode(j):mesh%xcnode(j+1)-1))
      xc(:,j) = sum(mesh%x(:,cn),dim=2) / size(cn)
    end associate
    T1(j) = 300.0_r8 + 2.5_r8*xc(1,j) - 1.25_r8*xc(2,j) + 0.1_r8*j
    T2(j) = 900.0_r8 - 3.0_r8*xc(1,j) + 0.7_r8*xc(2,j)**2
  end do
  in1 = .false.; in2 = .false.
  do j = 1, mesh%ncell
    in1(j) = btest(mesh%cell_set_mask(j), find_bit(1))
    in2(j) = btest(mesh%cell_set_mask(j), find_bit(2))
  end do
  if (count(in1) == 0 .or. count(in2) == 0) error stop 'bad cell sets'

  ! f1(t,x,y,z,T) = 2 + 3t + 0.5x - 0.25y + 1.5 tT + 0.004 T^2 - 0.3 xT
  c1 = [2.0_r8, 3.0_r8, 0.5_r8, -0.25_r8, 1.5_r8, 0.004_r8, -0.3_r8]
  e1 = 0
  e1(1,2) = 1
  e1(2,3) = 1
  e1(3,4) = 1
  e1(1,5) = 1; e1(5,5) = 1
  e1(5,6) = 2
  e1(2,7) = 1; e1(5,7) = 1
  ! f2(t,x,y,z,T) = 7 - 0.01 T
  c2 = [7.0_r8]
  e2 = 0

  call sa%init(mesh)
  call alloc_mpoly_scalar_func(f, c1, e1)
  call sa%add(f, [1], stat, errmsg)
  if (stat /= 0) error stop 'add 1'
  block
    real(r8) :: c3(2); integer :: e3(5,2)
    c3 = [7.0_r8, -0.01_r8]; e3 = 0; e3(5,2) = 1
    call alloc_mpoly_scalar_func(f, c3, e3)
  end block
  call sa%add(f, [2], stat, errmsg)
  if (stat /= 0) error stop 'add 2'
  call sa%assemble
#ifdef PREALLOC
  if (.not.allocated(sa%value)) then
    allocate(sa%value(mesh%ncell))
    sa%value = 0
  end if
#endif

  call sb%init(mesh)
  block
    real(r8) :: c4(2); integer :: e4(2,2)
    c4 = [1.0_r8, 0.75_r8]; e4 = 0; e4(1,2) = 1; e4(2,2) = 1
    call alloc_mpoly_scalar_func(f, c4, e4)
  end block
  call sb%add(f, [1], stat, errmsg)
  if (stat /= 0) error stop 'add 4'
  call alloc_const_scalar_func(f, 4.5_r8)
  call sb%add(f, [2], stat, errmsg)
  if (stat /= 0) error stop 'add 3'
  call sb%assemble
#ifdef PREALLOC
  if (.not.allocated(sb%value)) then
    allocate(sb%value(mesh%ncell))
    sb%value = 0
  end if
#endif

  nfail = 0
  call sa%compute(0.5_r8, T1);  call check_a(0.5_r8, T1, 'A1')
  call sa%compute(0.5_r8, T2);  call check_a(0.5_r8, T2, 'A2')
  call sa%compute(1.75_r8, T2); call check_a(1.75_r8, T2, 'A3')
  call sa%compute(1.75_r8, T1); call check_a(1.75_r8, T1, 'A4')
  call sb%compute(0.5_r8, T1);  call check_b(0.5_r8, 'B1')
  call sb%compute(2.0_r8, T2);  call check_b(2.0_r8, 'B2')
  call sb%compute(2.0_r8, T1);  call check_b(2.0_r8, 'B3')

  if (nfail == 0) then
    print '(a)', 'UNIT-RESULT: OK'
  else
    print '(a,i0)', 'UNIT-RESULT: FAILURES=', nfail
  end if
  call halt_parallel_communication

contains

  integer function find_bit(id)
    integer, intent(in) :: id
    integer :: k
    find_bit = -1
    do k = size(mesh%cell_set_id), 1, -1
      if (mesh%cell_set_id(k) == id) then
        find_bit = k
        return
      end if
    end do
    error stop 'cell set id not found'
  end function

  real(r8) function fref(tt, x, temp)
    real(r8), intent(in) :: tt, x(3), temp
    fref = 2 + 3*tt + 0.5_r8*x(1) - 0.25_r8*x(2) + 1.5_r8*tt*temp + 0.004_r8*temp**2 - 0.3_r8*x(1)*temp
  end function

  subroutine check_a(t, Tv, tag)
    real(r8), intent(in) :: t, Tv(:)
    character(*), intent(in) :: tag
    integer :: k, nbad
    real(r8) :: ref
    if (.not.allocated(sa%value)) error stop 'value not allocated'
    if (size(sa%value) < mesh%ncell_onP) then
      nfail = nfail + 1
      write(error_unit,'(2a)') tag, ': value array too small'
      return
    end if
    nbad = 0
    do k = 1, mesh%ncell_onP
      if (in1(k)) then
        ref = fref(t, xc(:,k), Tv(k))
      else if (in2(k)) then
        ref = 7.0_r8 - 0.01_r8*Tv(k)
      else
        cycle
      end if
      if (.not.(abs(sa%value(k) - ref) <= 1.0e-10_r8*max(1.0_r8,abs(ref)))) then
        nbad = nbad + 1
        if (nbad <= 5) write(error_unit,'(a,a,i0,2(a,es22.14))') tag, ': cell ', k, ' got ', sa%value(k), ' expected ', ref
      end if
    end do
    if (nbad > 0) nfail = nfail + 1
  end subroutine

  subroutine check_b(t, tag)
    real(r8), intent(in) :: t
    character(*), intent(in) :: tag
    integer :: k, nbad
    real(r8) :: ref
    if (.not.allocated(sb%value)) error stop 'value not allocated'
    if (size(sb%value) < mesh%ncell_onP) error stop 'value too small'
    nbad = 0
    do k = 1, mesh%ncell_onP
      if (in1(k)) then
        ref = 1.0_r8 + 0.75_r8*t*xc(1,k)
      else if (in2(k)) then
        ref = 4.5_r8
      else
        cycle
      end if
      if (.not.(abs(sb%value(k) - ref) <= 1.0e-12_r8*max(1.0_r8,abs(ref)))) nbad = nbad + 1
    end do
    if (nbad > 0) then
      nfail = nfail + 1
      write(error_unit,'(a,a,i0)') tag, ': bad cells = ', nbad
    end if
  end subroutine

end program
F90EOF

MPIMOD=/usr/lib/x86_64-linux-gnu/fortran/gfortran-mod-15/openmpi
gfortran-11 -cpp -DPREALLOC -O0 -ffree-line-length-none \
  -I"$B/modules" -I"$TPL/lib" -I"$MPIMOD" ut.F90 -o ut \
  -L"$B/src/truchas" -ltruchas -L"$TPL/lib" -lpetaca \
  -Wl,-rpath,"$B/src/truchas:$TPL/lib" > compile.log 2>&1 \
  || { cat compile.log | head -n 60; fail "unit-check program failed to compile against the scalar_cell_func2 interface"; }

for np in 1; do
  echo "== unit check on $np rank(s)"
  rm -rf "run$np"; mkdir "run$np"
  ( cd "run$np" && timeout 300 mpiexec --oversubscribe -n "$np" ../ut ../mesh.gen > out.log 2>&1 ) || true
  grep -vi "exodus\|build process" "run$np/out.log" | grep -E "UNIT-RESULT|got|bad|stop|STOP|error|Error" | head -n 20 || true
  n_ok=$(grep -c "UNIT-RESULT: OK" "run$np/out.log" || true)
  n_bad=$(grep -c "UNIT-RESULT: FAIL" "run$np/out.log" || true)
  [[ "$n_ok" -eq "$np" && "$n_bad" -eq 0 ]] || fail "unit check failed on $np rank(s)"
done

echo "== no-regression check on existing heat-transfer tests"
/opt/truchas-tools/test-truchas.sh -N -R '^(1d-ss-hc-xlinear-hex|enthalpy1|htvoid1)$' > "$SCRATCH/list.log" 2>&1 || true
ntests=$(grep -c "Test *#" "$SCRATCH/list.log" || true)
[[ "$ntests" -eq 3 ]] || { cat "$SCRATCH/list.log"; fail "expected regression tests not found"; }
TEST_JOBS=3 /opt/truchas-tools/test-truchas.sh -R '^(1d-ss-hc-xlinear-hex|enthalpy1|htvoid1)$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -n 60 "$SCRATCH/ctest.log"; fail "existing heat-transfer regression tests failed"; }

echo PASS
