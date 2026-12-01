#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
U="$SRC/src/truchas/utilities"
T="$SRC/src/truchas/toolpath"
[[ -d $T && -d $U ]] || fail "toolpath/utilities source directories not found under $SRC"
[[ -f $TPL/lib/libpetaca.so ]] || fail "petaca not found in $TPL"

B="$SCRATCH/build"; mkdir -p "$B"; cd "$B"
FFLAGS=(-cpp -DNDEBUG -O1 -g -fimplicit-none -ffree-line-length-none -I"$U" -I"$TPL/lib" -I"$B" -J"$B")

# ---- stub modules replacing the MPI/IO-heavy parts of Truchas ----
cat > stub_parallel_communication.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  public :: broadcast, global_any, global_all
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1, delta_IOP = 1
  logical, public, save :: is_IOP = .true.
contains
  subroutine broadcast(x)
    type(*), dimension(..), intent(inout) :: x
  end subroutine
  logical function global_any(x)
    logical, intent(in) :: x
    global_any = x
  end function
  logical function global_all(x)
    logical, intent(in) :: x
    global_all = x
  end function
end module
EOF
cat > stub_tls.F90 <<'EOF'
module truchas_logging_services
  implicit none
  private
  public :: TLS_initialize, TLS_finalize, TLS_set_verbosity, TLS_logging_unit
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP
  public :: TLS_panic, TLS_debug, TLS_debug_unit
  type, public :: verb_level
    integer :: level
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  type(verb_level), save, public :: TLS_verbosity = verb_level(1)
  interface TLS_info
    module procedure TLS_info_scalar, TLS_info_array, TLS_info_advance
  end interface
  interface TLS_warn
    module procedure TLS_warn_scalar, TLS_warn_array
  end interface
  interface TLS_error
    module procedure TLS_error_scalar, TLS_error_array
  end interface
contains
  subroutine TLS_initialize
  end subroutine
  subroutine TLS_finalize
  end subroutine
  subroutine TLS_set_verbosity(verbosity)
    type(verb_level), intent(in) :: verbosity
    TLS_verbosity = verbosity
  end subroutine
  integer function TLS_logging_unit()
    TLS_logging_unit = 6
  end function
  integer function TLS_debug_unit() result(unit)
    unit = 6
  end function
  subroutine TLS_debug(message)
    character(*), intent(in) :: message
  end subroutine
  subroutine TLS_info_scalar(message, verbosity)
    character(*), intent(in) :: message
    type(verb_level), intent(in), optional :: verbosity
  end subroutine
  subroutine TLS_info_array(message, verbosity)
    character(*), intent(in) :: message(:)
    type(verb_level), intent(in), optional :: verbosity
  end subroutine
  subroutine TLS_info_advance(message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
  end subroutine
  subroutine TLS_warn_scalar(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'TLS_WARN: ', message
  end subroutine
  subroutine TLS_warn_array(message)
    character(*), intent(in) :: message(:)
    write(*,'(2a)') 'TLS_WARN: ', message
  end subroutine
  subroutine TLS_error_scalar(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'TLS_ERROR: ', message
  end subroutine
  subroutine TLS_error_array(message)
    character(*), intent(in) :: message(:)
    write(*,'(2a)') 'TLS_ERROR: ', message
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'TLS_FATAL: ', message
    error stop 7
  end subroutine
  subroutine TLS_fatal_if_any(errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_fatal_if_IOP(errc, message)
    logical, intent(in) :: errc
    character(*), intent(in) :: message
    if (errc) call TLS_fatal(message)
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    write(*,'(2a)') 'TLS_PANIC: ', message
    error stop 8
  end subroutine
  subroutine TLS_exit
    error stop 9
  end subroutine
end module
EOF

OBJS=()
for f in stub_parallel_communication.F90 stub_tls.F90 "$U/kinds.F90" "$U/string_utilities.F90" \
         "$U/input_utilities.F90" "$U/truchas_env.F90" "$U/f90_assert.F90"; do
  o="$B/$(basename "$f" .F90).o"
  $FC "${FFLAGS[@]}" -c "$f" -o "$o" > "$B/err.txt" 2>&1 || { cat "$B/err.txt"; fail "could not compile support file $f"; }
  OBJS+=("$o")
done

# ---- compile all toolpath sources (dependency order resolved by retry) ----
pending=("$T"/*.F90)
for pass in $(seq 1 12); do
  left=()
  for f in "${pending[@]}"; do
    o="$B/tp_$(basename "$f" .F90).o"
    if $FC "${FFLAGS[@]}" -c "$f" -o "$o" > "$B/err_$(basename "$f").txt" 2>&1; then
      OBJS+=("$o")
    else
      left+=("$f")
    fi
  done
  pending=("${left[@]+"${left[@]}"}")
  (( ${#pending[@]} == 0 )) && break
done
if (( ${#pending[@]} > 0 )); then
  for f in "${pending[@]}"; do echo "--- $f"; head -20 "$B/err_$(basename "$f").txt"; done
  fail "toolpath sources failed to compile"
fi

# ---- test programs ----
cat > test_partition.F90 <<'EOF'
program test_partition
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use toolpath_type
  use toolpath_factory
  use parameter_list_type
  use xyz_motion_class
  use dwell_xyz_motion_type
  use linear_xyz_motion_type
  use sha1_hash_type
  implicit none
  integer :: nfail = 0

  call motion_tests
  call path_tests

  if (nfail == 0) then
    write(*,'(a)') 'ALLOK'
  else
    write(*,'(a,i0)') 'NFAIL=', nfail
  end if

contains

  subroutine check(cond, msg)
    logical, intent(in) :: cond
    character(*), intent(in) :: msg
    if (.not.cond) then
      nfail = nfail + 1
      write(*,'(2a)') 'CHECK FAILED: ', msg
    end if
  end subroutine

  subroutine check_linear(m, ds, label)
    type(linear_xyz_motion), intent(in) :: m
    real(r8), intent(in) :: ds
    character(*), intent(in) :: label
    real(r8), allocatable :: t(:)
    real(r8) :: L, h, d, tol
    integer :: n, j
    t = m%partition(ds)
    L = norm2(m%final_coord() - m%start_coord())
    n = ceiling(L/ds)
    h = L/n
    tol = 1.0e-9_r8*max(1.0_r8, L)
    call check(size(t) == n+1, label//': wrong number of partition times')
    if (size(t) /= n+1) return
    call check(abs(t(1)-m%start_time()) <= 1e-10_r8*max(1.0_r8,abs(m%start_time())), label//': first time /= start time')
    call check(abs(t(n+1)-m%final_time()) <= 1e-10_r8*max(1.0_r8,abs(m%final_time())), label//': last time /= final time')
    do j = 1, n
      call check(t(j+1) > t(j), label//': times not strictly increasing')
      d = norm2(m%coord(t(j+1)) - m%coord(t(j)))
      call check(abs(d-h) <= tol, label//': sub-interval arclength not equal to L/n')
      call check(d <= ds*(1+1e-9_r8), label//': sub-interval arclength exceeds ds')
    end do
  end subroutine

  subroutine motion_tests
    type(linear_xyz_motion) :: lm
    type(dwell_xyz_motion) :: dm
    class(xyz_motion), allocatable :: xm
    real(r8), allocatable :: t(:)
    lm = linear_xyz_motion(0.25_r8, [1.0_r8,2.0_r8,3.0_r8], [3.0_r8,-4.0_r8,0.0_r8], 2.0_r8)
    call check_linear(lm, 0.37_r8, 'linear-noaccel')
    call check_linear(lm, 7.3_r8, 'linear-noaccel-bigds')
    lm = linear_xyz_motion(-1.0_r8, [0.0_r8,0.0_r8,0.0_r8], [2.0_r8,1.0_r8,2.0_r8], 1.5_r8, 4.0_r8)
    call check_linear(lm, 0.13_r8, 'linear-sym-cruise')
    lm = linear_xyz_motion(2.0_r8, [0.5_r8,0.0_r8,-1.0_r8], [2.0_r8,-1.0_r8,1.0_r8], 1.0_r8, 2.0_r8, 6.0_r8)
    call check_linear(lm, 0.11_r8, 'linear-asym-cruise')
    lm = linear_xyz_motion(2.0_r8, [0.5_r8,0.0_r8,-1.0_r8], [2.0_r8,-1.0_r8,1.0_r8], 1.0_r8, 7.0_r8, 0.9_r8)
    call check_linear(lm, 0.23_r8, 'linear-asym-cruise2')
    lm = linear_xyz_motion(0.0_r8, [0.0_r8,1.0_r8,0.0_r8], [0.0_r8,3.0_r8,0.0_r8], 10.0_r8, 1.0_r8, 2.0_r8)
    call check_linear(lm, 0.37_r8, 'linear-noattain')
    lm = linear_xyz_motion(5.0_r8, [0.0_r8,1.0_r8,0.0_r8], [0.0_r8,0.0_r8,-0.7_r8], 3.0_r8, 0.5_r8)
    call check_linear(lm, 0.06_r8, 'linear-noattain-sym')
    allocate(xm, source=lm)
    t = xm%partition(0.06_r8)
    call check(size(t) == ceiling(0.7_r8/0.06_r8)+1, 'class(xyz_motion) partition: wrong size')
    deallocate(xm)
    dm = dwell_xyz_motion([1.0_r8,2.0_r8,3.0_r8], t0=1.5_r8, dt=2.25_r8)
    t = dm%partition(0.1_r8)
    call check(size(t) == 2, 'dwell: partition must have 2 times')
    if (size(t) == 2) then
      call check(abs(t(1)-1.5_r8) <= 1e-12_r8 .and. abs(t(2)-3.75_r8) <= 1e-12_r8, 'dwell: wrong partition times')
    end if
    allocate(xm, source=dm)
    t = xm%partition(100.0_r8)
    call check(size(t) == 2, 'class(xyz_motion) dwell partition: wrong size')
  end subroutine

  subroutine build_path(tp, cmd, t0, r0)
    type(toolpath), allocatable, intent(out) :: tp
    character(*), intent(in) :: cmd
    real(r8), intent(in) :: t0, r0(3)
    type(parameter_list) :: params
    integer :: stat
    character(:), allocatable :: errmsg
    call params%set('start-time', t0)
    call params%set('start-coord', r0)
    call params%set('command-string', cmd)
    call alloc_toolpath(tp, params, stat, errmsg)
    if (stat /= 0) then
      write(*,'(2a)') 'toolpath creation failed: ', errmsg
      error stop 3
    end if
  end subroutine

  subroutine pos(tp, t, r)
    type(toolpath), intent(inout) :: tp
    real(r8), intent(in) :: t
    real(r8), intent(out) :: r(3)
    call tp%set_segment(t)
    call tp%get_position(t, r)
  end subroutine

  subroutine check_path_partition(tp, ds, label)
    type(toolpath), intent(inout) :: tp
    real(r8), intent(in) :: ds
    character(*), intent(in) :: label
    real(r8), allocatable :: starts(:), bnd(:), time(:), coord(:,:), time2(:), coord2(:,:)
    character(:), allocatable :: hash(:), hash2(:)
    real(r8) :: r(3), ra(3), rb(3), L, h, d, tscale
    integer :: nseg, k, j, i, npts, n, first, last
    type(sha1_hash) :: sh
    character(:), allocatable :: hx

    call tp%set_partition(ds)
    call tp%get_partition(time=time, coord=coord, hash=hash)
    call tp%get_partition(time=time2)
    call tp%get_partition(coord=coord2)
    call tp%get_partition(hash=hash2)

    call tp%get_segment_starts(starts)
    nseg = size(starts) - 1
    bnd = starts
    tscale = max(1.0_r8, maxval(abs(bnd)))

    npts = 1
    do k = 1, nseg
      call pos(tp, bnd(k), ra); call pos(tp, bnd(k+1), rb)
      L = norm2(rb-ra)
      if (L == 0) then
        npts = npts + 1
      else
        npts = npts + ceiling(L/ds)
      end if
    end do

    call check(allocated(time) .and. allocated(coord) .and. allocated(hash), label//': get_partition did not return data')
    if (.not.(allocated(time) .and. allocated(coord) .and. allocated(hash))) return
    call check(size(time) == npts, label//': wrong number of partition points')
    call check(size(coord,1) == 3 .and. size(coord,2) == size(time), label//': COORD shape wrong')
    call check(size(hash) == size(time), label//': HASH size wrong')
    if (size(time) /= npts .or. size(coord,1) /= 3 .or. size(coord,2) /= npts .or. size(hash) /= npts) return
    call check(allocated(time2) .and. allocated(coord2) .and. allocated(hash2), label//': single-argument get_partition failed')
    if (allocated(time2)) call check(all(time2 == time), label//': inconsistent TIME')
    if (allocated(coord2)) call check(all(coord2 == coord), label//': inconsistent COORD')
    if (allocated(hash2)) call check(all(hash2 == hash), label//': inconsistent HASH')

    call check(abs(time(1)-bnd(1)) <= 1e-10_r8*tscale, label//': first time is not path start time')
    call check(abs(time(npts)-bnd(nseg+1)) <= 1e-10_r8*tscale, label//': last time is not path final time')
    do j = 1, npts-1
      call check(time(j+1) > time(j), label//': times not strictly increasing')
    end do
    do j = 1, npts
      call pos(tp, time(j), r)
      call check(maxval(abs(r-coord(:,j))) <= 1e-9_r8*max(1.0_r8,maxval(abs(r))), label//': COORD does not match path position')
    end do
    do k = 1, nseg
      first = minloc(abs(time-bnd(k)),1)
      last  = minloc(abs(time-bnd(k+1)),1)
      call check(abs(time(first)-bnd(k)) <= 1e-10_r8*tscale, label//': segment start time missing')
      call check(abs(time(last)-bnd(k+1)) <= 1e-10_r8*tscale, label//': segment end time missing')
      call pos(tp, bnd(k), ra); call pos(tp, bnd(k+1), rb)
      L = norm2(rb-ra)
      if (L == 0) then
        n = 1
      else
        n = ceiling(L/ds)
      end if
      call check(last-first == n, label//': wrong number of sub-intervals in a segment')
      if (last-first /= n) cycle
      h = L/n
      do j = first, last-1
        d = norm2(coord(:,j+1)-coord(:,j))
        call check(abs(d-h) <= 1e-9_r8*max(1.0_r8,L), label//': sub-interval arclength not L/n')
        call check(d <= ds*(1+1e-9_r8), label//': sub-interval arclength exceeds ds')
      end do
    end do
    call check(len(hash) == 7, label//': hash length is not 7')
    do j = 1, npts
      call sh%update(coord(:,j))
      hx = sh%hexdigest()
      call check(hash(j) == hx(1:7), label//': hash is not the 7-char SHA1 prefix of the coordinates')
      do i = 1, j-1
        if (all(coord(:,i) == coord(:,j))) then
          call check(hash(i) == hash(j), label//': equal coordinates with different hashes')
        else
          call check(hash(i) /= hash(j), label//': hash collision')
        end if
      end do
    end do
  end subroutine

  subroutine path_tests
    type(toolpath), allocatable :: tp
    character(*), parameter :: cmd1 = '[["dwell",2.0],["moverel",[3,4,0],2.0],["dwell",0.5],' // &
        '["moverel",[-1,0,2],1.5,4.0],["moverel",[0,0,-0.7],3.0,0.5,0.8],["setflag",1],' // &
        '["moverel",[2,-1,1],1.0,2.0,6.0],["dwell",1],["moverel",[0,3,0],10,1,2],["clrflag",1],["dwell",0.25]]'
    character(*), parameter :: cmd2 = '[["moverel",[0.3,0.4,1.2],0.5]]'
    character(*), parameter :: cmd3 = '[["dwell",1.0],["dwell",2.0]]'
    call build_path(tp, cmd1, 1.5_r8, [0.1_r8,0.2_r8,0.3_r8])
    call check_path_partition(tp, 0.37_r8, 'path1-ds0.37')
    call check_path_partition(tp, 1.1_r8, 'path1-ds1.1')
    call check_path_partition(tp, 0.083_r8, 'path1-ds0.083')
    call build_path(tp, cmd2, -2.0_r8, [1.0_r8,1.0_r8,1.0_r8])
    call check_path_partition(tp, 0.21_r8, 'path2')
    call build_path(tp, cmd3, 0.0_r8, [0.0_r8,0.0_r8,0.0_r8])
    call check_path_partition(tp, 0.5_r8, 'path3-dwell')
  end subroutine

end program
EOF

cat > test_namelist.F90 <<'EOF'
program test_namelist
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use toolpath_namelist
  use toolpath_table
  use toolpath_type
  use truchas_env, only: input_dir, output_dir
  implicit none
  integer :: lun, j
  type(toolpath), pointer :: tp
  real(r8), allocatable :: time(:), coord(:,:)
  character(:), allocatable :: hash(:)
  character(256) :: fname
  call get_command_argument(1, fname)
  input_dir = './'; output_dir = './'
  open(newunit=lun, file=trim(fname), action='read', status='old')
  call read_toolpath_namelists(lun)
  close(lun)
  write(*,'(a)') 'READ_DONE'
  tp => toolpath_ptr('a')
  if (.not.associated(tp)) error stop 11
  call tp%get_partition(time=time, coord=coord, hash=hash)
  write(*,'(a,i0)') 'NA=', size(time)
  do j = 1, size(time)-1
    write(*,'(a,es24.16)') 'A_DS=', norm2(coord(:,j+1)-coord(:,j))
  end do
  tp => toolpath_ptr('b')
  if (.not.associated(tp)) error stop 12
  call tp%get_partition(time=time, coord=coord)
  write(*,'(a,i0)') 'NB=', size(time)
  do j = 1, size(time)-1
    write(*,'(a,es24.16)') 'B_DS=', norm2(coord(:,j+1)-coord(:,j))
  end do
  write(*,'(a)') 'NAMELIST_DONE'
end program
EOF

cat > test_discont.F90 <<'EOF'
program test_discont
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use toolpath_type
  use xyz_motion_class
  use dwell_xyz_motion_type
  use linear_xyz_motion_type
  implicit none
  type(toolpath) :: tp
  class(xyz_motion), allocatable :: move
  real(r8), allocatable :: time(:)
  call tp%append_path_segment(new_start_segment(0.0_r8, [0.0_r8,0.0_r8,0.0_r8], 0))
  allocate(move, source=linear_xyz_motion(0.0_r8, [1.0_r8,0.0_r8,0.0_r8], [1.0_r8,0.0_r8,0.0_r8], 1.0_r8))
  call tp%append_path_segment(new_path_segment(move, 0))
  call tp%append_path_segment(new_final_segment(1.0_r8, [2.0_r8,0.0_r8,0.0_r8], 0))
  write(*,'(a)') 'BUILT'
  call tp%set_partition(0.1_r8)
  call tp%get_partition(time=time)
  write(*,'(a)') 'DISCONT_NOT_REJECTED'
end program
EOF

LIBS=(-L"$TPL/lib" -Wl,-rpath,"$TPL/lib" -lpetaca -lyajl)
for p in test_partition test_namelist test_discont; do
  $FC "${FFLAGS[@]}" "$p.F90" "${OBJS[@]}" "${LIBS[@]}" -o "$p" > "err_$p.txt" 2>&1 || { head -30 "err_$p.txt"; fail "test program $p failed to compile/link (interface mismatch or missing feature)"; }
done
export LD_LIBRARY_PATH="$TPL/lib:${LD_LIBRARY_PATH:-}"

# ---- 1. motion and toolpath partition properties ----
out=$(timeout 120 ./test_partition 2>&1); rc=$?
echo "$out" | head -40
[[ $rc -eq 0 ]] || fail "test_partition exited with status $rc"
echo "$out" | grep -qx 'ALLOK' || fail "partition property checks failed"

# ---- 2. namelist PARTITION_DS ----
cat > ok.inp <<'EOF'
&TOOLPATH
  name = 'a'
  command_string = '[["moverel",[10,0,0],1]]'
  partition_ds = 3.0
/
&TOOLPATH
  name = 'b'
  coord_scale_factor = 0.01
  command_string = '[["moverel",[100,0,0],1],["dwell",1]]'
  partition_ds = 30.0
/
&TOOLPATH
  name = 'c'
  command_string = '[["moverel",[1,0,0],1]]'
/
EOF
out=$(timeout 60 ./test_namelist ok.inp 2>&1); rc=$?
echo "$out"
[[ $rc -eq 0 ]] || fail "namelist test exited with status $rc"
echo "$out" | grep -qx 'NAMELIST_DONE' || fail "namelist test incomplete"
echo "$out" | grep -qx 'NA=5' || fail "toolpath 'a' partition should have 5 points"
echo "$out" | grep -qx 'NB=6' || fail "toolpath 'b' partition should have 6 points (PARTITION_DS scaled by COORD_SCALE_FACTOR)"
python3 - "$out" <<'EOF' || fail "namelist partition spacings wrong"
import sys
a=[];b=[]
for l in sys.argv[1].splitlines():
    if l.startswith('A_DS='): a.append(float(l[5:]))
    if l.startswith('B_DS='): b.append(float(l[5:]))
ok = len(a)==4 and all(abs(x-2.5)<1e-9 for x in a)
ok = ok and len(b)==5 and all(abs(x-0.25)<1e-11 for x in b[:4]) and abs(b[4])<1e-14
sys.exit(0 if ok else 1)
EOF

for bad in 0.0 -2.5; do
  cat > bad.inp <<EOF
&TOOLPATH
  name = 'bad'
  command_string = '[["moverel",[10,0,0],1]]'
  partition_ds = $bad
/
EOF
  out=$(timeout 60 ./test_namelist bad.inp 2>&1); rc=$?
  echo "$out" | tail -3
  [[ $rc -ne 0 ]] || fail "PARTITION_DS=$bad was not rejected"
  echo "$out" | grep -q 'TLS_FATAL' || fail "PARTITION_DS=$bad not rejected via a fatal input error"
  echo "$out" | grep -q 'READ_DONE' && fail "PARTITION_DS=$bad: reading namelists completed"
done

# ---- 3. discontinuous path must be rejected ----
out=$(timeout 60 ./test_discont 2>&1); rc=$?
echo "$out" | tail -3
echo "$out" | grep -qx 'BUILT' || fail "discontinuous-path test could not build path"
echo "$out" | grep -q 'DISCONT_NOT_REJECTED' && fail "set_partition accepted a discontinuous path"
[[ $rc -ne 0 ]] || fail "set_partition on discontinuous path did not terminate abnormally"

echo PASS
exit 0
