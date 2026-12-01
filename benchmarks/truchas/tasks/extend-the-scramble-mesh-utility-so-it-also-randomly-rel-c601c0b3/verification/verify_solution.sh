#!/bin/bash
# Hidden verifier: scramble mesh utility must be built by CMake and must relabel
# hex/wedge/pyramid/tet elements with valid symmetries and consistent sideset faces.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/tools/mesh_processors" && ! -d "$SRC/src/tools/mesh_processors" ]]; then
  SRC="$SRC/truchas"
fi
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -d "$SRC/src/tools/mesh_processors" ]] || fail "mesh_processors directory not found under $SRC"

H="$SCRATCH/harness"; B="$SCRATCH/build"; W="$SCRATCH/bin"; R="$SCRATCH/run"
mkdir -p "$H" "$B" "$W" "$R"

# cpp wrapper: the legacy 'cpp -ansi' invocation breaks Fortran '//' concatenation
# with modern GNU cpp; use traditional mode instead.
cat > "$W/cpp" <<'EOS'
#!/bin/bash
args=()
for a in "$@"; do [[ $a == -ansi ]] && continue; args+=("$a"); done
exec /usr/bin/cpp -traditional-cpp "${args[@]}"
EOS
chmod +x "$W/cpp"
export PATH="$W:$PATH"

cat > "$H/CMakeLists.txt" <<'EOS'
cmake_minimum_required(VERSION 3.5)
project(ScrambleHarness C Fortran)
set(TSRC "$ENV{VERIFY_TRUCHAS_SRC}")
set(CMAKE_MODULE_PATH "${TSRC}/cmake" "${TSRC}/cmake/Modules" "${TSRC}/cmake/Utils")
include(SetMacros)
include(PrintVariable)
include(BuildWhitespaceString)
include(FortranPreprocessFiles)
set(Truchas_SOURCE_DIR ${TSRC})
set(TruchasExe_SOURCE_DIR ${TSRC}/src/truchas)
set(TruchasExe_BINARY_DIR ${CMAKE_BINARY_DIR})
set(Truchas_BINARY_DIR ${CMAKE_BINARY_DIR})
set(Truchas_MODULE_DIR ${CMAKE_BINARY_DIR}/modules)
set(CMAKE_Fortran_MODULE_DIRECTORY ${Truchas_MODULE_DIR})
set(CMAKE_Fortran_FLAGS "${CMAKE_Fortran_FLAGS} -ffree-line-length-none")
set(Truchas_PREPROCESSOR cpp -ansi -DNDEBUG)
set(Truchas_FPP_FLAGS)
set(TPL "$ENV{VERIFY_TPL}")
set(NETCDF_INCLUDE_DIR ${TPL}/include)
set(NETCDF_INCLUDE_DIRS ${TPL}/include)
set(EXODUS_INCLUDE_DIR ${TPL}/include)
set(Danu_Fortran_MODULE_DIR ${CMAKE_BINARY_DIR}/danu_modules)
file(MAKE_DIRECTORY ${Danu_Fortran_MODULE_DIR})
set(Truchas_BIN_INSTALL_DIR ${CMAKE_BINARY_DIR}/inst/bin)
set(Truchas_LIBRARY_INSTALL_DIR ${CMAKE_BINARY_DIR}/inst/lib)
add_library(truchas STATIC
  ${TSRC}/src/truchas/utilities/string_utilities.F90
  ${TSRC}/src/truchas/exodus/exodus_c_binding.F90
  ${TSRC}/src/truchas/exodus/exodus_file_type.F90
  ${TSRC}/src/truchas/exodus/exodus_mesh_type.F90
  ${TSRC}/src/truchas/exodus/exodus_mesh_io.F90)
set(Truchas_LINK_LIBS ${TPL}/lib/libexodus.so ${TPL}/lib/libnetcdf.so)
target_link_libraries(truchas ${Truchas_LINK_LIBS})
set(CMAKE_BUILD_RPATH ${TPL}/lib)
add_subdirectory(${TSRC}/src/tools/mesh_processors ${CMAKE_BINARY_DIR}/mesh_processors)
add_executable(gen_mesh gen.f90)
target_link_libraries(gen_mesh truchas)
add_executable(check_mesh chk.f90)
target_link_libraries(check_mesh truchas)
EOS
cat > "$H/gen.f90" <<'EOS'
program gen
  use exodus_mesh_type
  use exodus_mesh_io
  implicit none
  integer, parameter :: NB = 7, NE = 600
  character(8) :: types(NB) = [character(8) :: 'HEX8','TETRA','TETRA4','WEDGE6','WEDGE','PYRAMID5','PYRAMID']
  integer :: nn(NB) = [8,4,4,6,6,5,5]
  integer :: nf(NB) = [6,4,4,5,5,5,5]
  type(exodus_mesh) :: mesh
  real(8) :: ref(3,8), off(3)
  integer :: b, j, k, f, g, node, nnode, m
  character(len=256) :: path

  call get_command_argument(1, path)
  nnode = NE*sum(nn)
  mesh%title = 'scramble verification mesh'
  mesh%num_dim = 3
  mesh%num_node = nnode
  mesh%num_elem = NB*NE
  mesh%num_eblk = NB
  mesh%num_nset = 1
  mesh%num_sset = NB
  allocate(mesh%coord(3,nnode))
  allocate(mesh%eblk(NB), mesh%nset(1), mesh%sset(NB))
  node = 0
  g = 0
  do b = 1, NB
    mesh%eblk(b)%id = 100 + b
    mesh%eblk(b)%num_elem = NE
    mesh%eblk(b)%elem_type = trim(types(b))
    allocate(mesh%eblk(b)%connect(nn(b),NE))
    call ref_coords(nn(b), ref)
    do j = 1, NE
      off = 2.0d0*[real(mod(g,30),8), real(mod(g/30,30),8), real(g/900,8)]
      g = g + 1
      do k = 1, nn(b)
        node = node + 1
        mesh%coord(:,node) = ref(:,k) + off
        mesh%eblk(b)%connect(k,j) = node
      end do
    end do
  end do
  mesh%nset(1)%id = 7
  mesh%nset(1)%num_node = 50
  allocate(mesh%nset(1)%node(50))
  mesh%nset(1)%node = [(3*k+1, k=1,50)]
  g = 0
  do b = 1, NB
    mesh%sset(b)%id = 10 + b
    mesh%sset(b)%num_side = NE*nf(b)
    allocate(mesh%sset(b)%elem(NE*nf(b)), mesh%sset(b)%face(NE*nf(b)))
    m = 0
    do f = 1, nf(b)
      do j = 1, NE
        m = m + 1
        mesh%sset(b)%elem(m) = g + j
        mesh%sset(b)%face(m) = 1 + mod(f + j, nf(b))
      end do
    end do
    g = g + NE
  end do
  call write_exodus_mesh(trim(path), mesh, 'verify', '1.0')

contains

  subroutine ref_coords(n, x)
    integer, intent(in) :: n
    real(8), intent(out) :: x(3,8)
    x = 0
    select case (n)
    case (8)
      x(:,1:8) = reshape([0,0,0, 1,0,0, 1,1,0, 0,1,0, 0,0,1, 1,0,1, 1,1,1, 0,1,1],[3,8])
    case (4)
      x(:,1:4) = reshape([0,0,0, 1,0,0, 0,1,0, 0,0,1],[3,4])
    case (6)
      x(:,1:6) = reshape([0,0,0, 1,0,0, 0,1,0, 0,0,1, 1,0,1, 0,1,1],[3,6])
    case (5)
      x(:,1:5) = reshape([0.d0,0.d0,0.d0, 1.d0,0.d0,0.d0, 1.d0,1.d0,0.d0, 0.d0,1.d0,0.d0, 0.5d0,0.5d0,1.d0],[3,5])
    end select
  end subroutine
end program
EOS
cat > "$H/chk.f90" <<'EOS'
program chk
  use exodus_mesh_type
  use exodus_mesh_io
  implicit none
  type(exodus_mesh) :: a, z
  character(len=256) :: pin, pout
  integer :: b, j, i, k, n, nfail, nfc, s, e, l, bb, ndist, gorder
  integer, allocatable :: fx(:), fs(:)
  integer :: q(8)
  integer(8), allocatable :: keys(:)
  integer(8) :: key
  logical :: found

  call get_command_argument(1, pin)
  call get_command_argument(2, pout)
  call read_exodus_mesh(trim(pin), a)
  call read_exodus_mesh(trim(pout), z)
  nfail = 0

  if (a%num_dim /= z%num_dim .or. a%num_node /= z%num_node .or. a%num_elem /= z%num_elem .or. &
      a%num_eblk /= z%num_eblk .or. a%num_nset /= z%num_nset .or. a%num_sset /= z%num_sset) then
    print *, 'ERROR: mesh sizes differ'
    error stop 1
  end if
  if (any(a%coord /= z%coord)) call fail('node coordinates changed')
  do n = 1, a%num_nset
    if (a%nset(n)%id /= z%nset(n)%id) call fail('node set id changed')
    if (size(a%nset(n)%node) /= size(z%nset(n)%node)) then
      call fail('node set size changed')
    else if (any(a%nset(n)%node /= z%nset(n)%node)) then
      call fail('node set changed')
    end if
  end do

  do b = 1, a%num_eblk
    if (a%eblk(b)%id /= z%eblk(b)%id) call fail('block id changed')
    if (a%eblk(b)%elem_type /= z%eblk(b)%elem_type) call fail('block elem type changed')
    if (any(shape(a%eblk(b)%connect) /= shape(z%eblk(b)%connect))) then
      print *, 'ERROR: connectivity shape changed for block', a%eblk(b)%id
      error stop 1
    end if
    n = size(a%eblk(b)%connect,1)
    call face_table(n, fx, fs, gorder)
    allocate(keys(0))
    do j = 1, a%eblk(b)%num_elem
      do i = 1, n
        found = .false.
        do k = 1, n
          if (z%eblk(b)%connect(i,j) == a%eblk(b)%connect(k,j)) then
            q(i) = k; found = .true.; exit
          end if
        end do
        if (.not.found) then
          call fail('element node set changed in block '//itoa(a%eblk(b)%id)//' elem '//itoa(j))
          goto 10
        end if
      end do
      do i = 1, n
        if (count(q(1:n) == i) /= 1) then
          call fail('element relabeling not a bijection in block '//itoa(a%eblk(b)%id))
          goto 10
        end if
      end do
      do k = 1, size(fx)-1
        found = .false.
        do l = 1, size(fx)-1
          if (same_cycle(z%eblk(b)%connect(fs(fx(k):fx(k+1)-1),j), a%eblk(b)%connect(fs(fx(l):fx(l+1)-1),j))) then
            found = .true.; exit
          end if
        end do
        if (.not.found) then
          call fail('relabeled element is not an orientation-preserving symmetry: block '// &
                    itoa(a%eblk(b)%id)//' elem '//itoa(j))
          goto 10
        end if
      end do
      key = 0
      do i = 1, n
        key = 10*key + q(i)
      end do
      if (all(q(1:n) == [(i,i=1,n)])) cycle
      if (.not.any(keys == key)) keys = [keys, key]
10    continue
    end do
    ndist = size(keys)
    print '(a,i0,3a,i0,a,i0)', 'block ', a%eblk(b)%id, ' (', a%eblk(b)%elem_type, &
        '): distinct non-identity relabelings used = ', ndist, ' of ', gorder-1
    if (ndist /= gorder-1) call fail('block '//itoa(a%eblk(b)%id)//' did not use all equivalent relabelings')
    deallocate(keys)
  end do

  do s = 1, a%num_sset
    if (a%sset(s)%id /= z%sset(s)%id .or. a%sset(s)%num_side /= z%sset(s)%num_side) then
      call fail('side set header changed'); cycle
    end if
    if (any(a%sset(s)%elem /= z%sset(s)%elem)) then
      call fail('side set element list changed'); cycle
    end if
    nfc = 0
    do j = 1, a%sset(s)%num_side
      e = a%sset(s)%elem(j)
      bb = 1; l = e
      do while (l > a%eblk(bb)%num_elem)
        l = l - a%eblk(bb)%num_elem; bb = bb + 1
      end do
      n = size(a%eblk(bb)%connect,1)
      call face_table(n, fx, fs, gorder)
      k = z%sset(s)%face(j)
      i = a%sset(s)%face(j)
      if (k < 1 .or. k > size(fx)-1) then
        nfc = nfc + 1; cycle
      end if
      if (.not.same_cycle(z%eblk(bb)%connect(fs(fx(k):fx(k+1)-1),l), a%eblk(bb)%connect(fs(fx(i):fx(i+1)-1),l))) &
          nfc = nfc + 1
    end do
    if (nfc > 0) call fail('side set '//itoa(a%sset(s)%id)//': '//itoa(nfc)//' sides no longer refer to the same oriented face')
  end do

  if (nfail > 0) then
    print *, 'CHECK FAILED with', nfail, 'errors'
    error stop 1
  end if
  print *, 'CHECK OK'

contains

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    if (nfail <= 30) print '(2a)', 'ERROR: ', msg
  end subroutine

  function itoa(i) result(s)
    integer, intent(in) :: i
    character(:), allocatable :: s
    character(16) :: buf
    write(buf,'(i0)') i
    s = trim(buf)
  end function

  logical function same_cycle(x, y)
    integer, intent(in) :: x(:), y(:)
    integer :: sh
    same_cycle = .false.
    if (size(x) /= size(y)) return
    do sh = 0, size(x)-1
      if (all(cshift(x, sh) == y)) then
        same_cycle = .true.; return
      end if
    end do
  end function

  subroutine face_table(n, xside, sides, order)
    integer, intent(in) :: n
    integer, allocatable, intent(out) :: xside(:), sides(:)
    integer, intent(out) :: order
    select case (n)
    case (8)
      xside = [1,5,9,13,17,21,25]
      sides = [1,2,6,5, 2,3,7,6, 3,4,8,7, 1,5,8,4, 1,4,3,2, 5,6,7,8]
      order = 24
    case (6)
      xside = [1,5,9,13,16,19]
      sides = [1,2,5,4, 2,3,6,5, 1,4,6,3, 1,3,2, 4,5,6]
      order = 6
    case (5)
      xside = [1,4,7,10,13,17]
      sides = [1,2,5, 2,3,5, 3,4,5, 4,1,5, 1,4,3,2]
      order = 4
    case (4)
      xside = [1,4,7,10,13]
      sides = [1,2,4, 2,3,4, 1,4,3, 1,3,2]
      order = 12
    case default
      print *, 'ERROR: unexpected nodes per element', n
      error stop 1
    end select
  end subroutine
end program
EOS

export VERIFY_TRUCHAS_SRC="$SRC" VERIFY_TPL="$TPL"
cmake -S "$H" -B "$B" -G Ninja -Wno-dev \
  -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
  > "$SCRATCH/configure.log" 2>&1 || { tail -40 "$SCRATCH/configure.log"; fail "CMake configure of mesh_processors failed"; }
cmake --build "$B" --parallel > "$SCRATCH/build.log" 2>&1 || { grep -i -B2 -A8 error "$SCRATCH/build.log" | head -60; fail "build failed"; }

EXE=""
while IFS= read -r f; do
  if [[ -x "$f" ]]; then EXE="$f"; break; fi
done < <(find "$B" -type f -name scramble | sort)
[[ -n "$EXE" ]] || fail "no 'scramble' executable produced by the CMake build of src/tools/mesh_processors"
echo "verify: scramble executable: $EXE"

"$B/gen_mesh" "$R/in.exo" > /dev/null 2>&1 || fail "could not generate test mesh"

run_case() {
  local tag="$1"; shift
  rm -f "$R/out_$tag.exo"
  ( cd "$R" && timeout 300 "$EXE" "$@" in.exo "out_$tag.exo" ) > "$R/scr_$tag.log" 2>&1 || { cat "$R/scr_$tag.log"; fail "scramble run ($tag) failed"; }
  [[ -s "$R/out_$tag.exo" ]] || fail "scramble ($tag) wrote no output mesh"
  timeout 300 "$B/check_mesh" "$R/in.exo" "$R/out_$tag.exo" 2>&1 | grep -v -e 'EXODUS: Warning' -e 'but was linked' -e 'probably an error in the build' | tee "$R/chk_$tag.log"
  grep -q 'CHECK OK' "$R/chk_$tag.log" || fail "output mesh check ($tag) failed"
}

run_case default
run_case seed -s 424242

echo PASS
