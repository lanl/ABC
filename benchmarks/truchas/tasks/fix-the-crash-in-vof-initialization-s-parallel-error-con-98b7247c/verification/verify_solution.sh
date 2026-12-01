#!/bin/bash
# Hidden verifier: VOF initialization error consolidation across MPI ranks.
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ ! -d "$SRC/src/truchas" && -d "$SRC/truchas/src/truchas" ]]; then SRC="$SRC/truchas"; fi
T="$SRC/src/truchas"
PGS="$SRC/src/packages/pgslib"
for f in "$T/setup/vof/compute_body_volumes_proc.F90" "$T/setup/vof/body_identifier_type.F90" \
         "$T/distributed_mesh/parallel_communication.F90" "$PGS/CMakeLists.txt"; do
  [[ -f $f ]] || fail "missing source file $f"
done

STUBS="$SCRATCH/stubs"; mkdir -p "$STUBS"
cat > "$STUBS/stub_tls.F90" <<'HARNESS_EOF'
module truchas_logging_services
  implicit none
  private
  type, public :: verb_level
    integer :: level = 1
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  type(verb_level), save, public :: TLS_verbosity = verb_level(1)
  public :: TLS_initialize, TLS_finalize, TLS_set_verbosity
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP, TLS_panic, TLS_debug
  interface TLS_info
    module procedure info_s, info_a, info_adv
  end interface
  interface TLS_warn
    module procedure warn_s, warn_a
  end interface
  interface TLS_error
    module procedure error_s, error_a
  end interface
contains
  subroutine TLS_initialize
  end subroutine
  subroutine TLS_finalize
  end subroutine
  subroutine TLS_set_verbosity(v)
    type(verb_level), intent(in) :: v
    TLS_verbosity = v
  end subroutine
  subroutine info_s(message, verbosity)
    character(*), intent(in) :: message
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') 'TLS_INFO: ' // trim(message)
  end subroutine
  subroutine info_a(message, verbosity)
    character(*), intent(in) :: message(:)
    type(verb_level), intent(in), optional :: verbosity
    integer :: i
    do i = 1, size(message)
      write(*,'(a)') 'TLS_INFO: ' // trim(message(i))
    end do
  end subroutine
  subroutine info_adv(message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(a)') 'TLS_INFO: ' // trim(message)
  end subroutine
  subroutine warn_s(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'TLS_WARN: ' // trim(message)
  end subroutine
  subroutine warn_a(message)
    character(*), intent(in) :: message(:)
    integer :: i
    do i = 1, size(message)
      write(*,'(a)') 'TLS_WARN: ' // trim(message(i))
    end do
  end subroutine
  subroutine error_s(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'TLS_ERROR: ' // trim(message)
  end subroutine
  subroutine error_a(message)
    character(*), intent(in) :: message(:)
    integer :: i
    do i = 1, size(message)
      write(*,'(a)') 'TLS_ERROR: ' // trim(message(i))
    end do
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'TLS_FATAL_CALLED: ' // trim(message)
    flush(6)
    error stop 97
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
    write(*,'(a)') 'TLS_PANIC_CALLED: ' // trim(message)
    flush(6)
    error stop 98
  end subroutine
  subroutine TLS_exit
    error stop 96
  end subroutine
  subroutine TLS_debug(message)
    character(*), intent(in) :: message
  end subroutine
end module truchas_logging_services

subroutine f90_assert(file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,i0)') 'ASSERTION_FAILED: ' // file // ':', line
  flush(6)
  error stop 99
end subroutine f90_assert
HARNESS_EOF

cat > "$STUBS/stub_mesh_a.F90" <<'HARNESS_EOF'
module unstr_mesh_type
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  implicit none
  private
  type, public :: unstr_mesh
    integer :: nnode = 0, ncell = 0, nnode_onP = 0, ncell_onP = 0
    real(r8), allocatable :: x(:,:), volume(:)
    integer, allocatable :: xcnode(:), cnode(:)
  end type unstr_mesh
end module unstr_mesh_type

module legacy_mesh_api
  implicit none
  private
  integer, public :: ncells = 0
end module legacy_mesh_api


HARNESS_EOF

cat > "$STUBS/stub_mesh_b.F90" <<'HARNESS_EOF'
module body_factories
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use body_class
  implicit none
  private
  public :: alloc_body
contains
  subroutine alloc_body(mesh, params, r, stat, errmsg)
    use unstr_mesh_type
    use parameter_list_type
    use box_body_type
    use background_body_type
    type(unstr_mesh), target, intent(in) :: mesh
    type(parameter_list), intent(inout) :: params
    class(body), allocatable, intent(out) :: r
    integer, intent(out) :: stat
    character(:), allocatable, intent(out) :: errmsg
    character(:), allocatable :: rtype
    real(r8), allocatable :: up(:), lo(:)
    call params%get('type', rtype, stat=stat, errmsg=errmsg)
    if (stat /= 0) return
    select case (rtype)
    case ('box')
      call params%get('upper-corner', up, stat=stat, errmsg=errmsg)
      if (stat /= 0) return
      call params%get('lower-corner', lo, stat=stat, errmsg=errmsg)
      if (stat /= 0) return
      allocate(r, source=box_body(up, lo, .true.))
    case ('background')
      allocate(r, source=background_body())
    case default
      stat = 1
      errmsg = 'unknown body type'
    end select
  end subroutine alloc_body
end module body_factories
HARNESS_EOF

cat > "$STUBS/driver.F90" <<'HARNESS_EOF'
program vof_err_driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parallel_util_module, only: parallel_init
  use parallel_communication
  use parameter_list_type
  use unstr_mesh_type
  use legacy_mesh_api, only: ncells
  use compute_body_volumes_proc
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH
  implicit none
  character(PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  type(unstr_mesh) :: mesh
  type(parameter_list) :: plist
  type(parameter_list), pointer :: b
  real(r8), allocatable :: vof(:,:)
  integer :: stat, scen, j, u
  character(:), allocatable :: errmsg
  character(16) :: arg
  real(r8) :: x0
  logical :: failing, stale

  call parallel_init(argv)
  call init_parallel_communication()
  call get_command_argument(1, arg)
  stale = (trim(arg) == 'stale')
  failing = .false.
  do j = 2, command_argument_count()
    call get_command_argument(j, arg)
    read(arg,*) scen
    if (scen == this_PE) failing = .true.
  end do

  x0 = real(this_PE - 1, r8)
  mesh%nnode = 8; mesh%nnode_onP = 8; mesh%ncell = 1; mesh%ncell_onP = 1
  allocate(mesh%x(3,8))
  mesh%x(:,1) = [x0+0, 0.0_r8, 0.0_r8]
  mesh%x(:,2) = [x0+1, 0.0_r8, 0.0_r8]
  mesh%x(:,3) = [x0+1, 1.0_r8, 0.0_r8]
  mesh%x(:,4) = [x0+0, 1.0_r8, 0.0_r8]
  mesh%x(:,5) = [x0+0, 0.0_r8, 1.0_r8]
  mesh%x(:,6) = [x0+1, 0.0_r8, 1.0_r8]
  mesh%x(:,7) = [x0+1, 1.0_r8, 1.0_r8]
  mesh%x(:,8) = [x0+0, 1.0_r8, 1.0_r8]
  mesh%xcnode = [1, 9]
  mesh%cnode = [(j, j=1,8)]
  mesh%volume = [1.0_r8]
  ncells = 1

  if (failing) then
    call add_box('b1', -1.0e3_r8, x0+0.5_r8)
    call add_box('b2', 1.0e4_r8, 2.0e4_r8)
  else
    call add_box('b1', -1.0e3_r8, x0+0.5_r8)
    call add_box('b2', x0+0.5_r8, 1.0e3_r8)
  end if

  if (stale) then
    errmsg = repeat('x', 4096)
    deallocate(errmsg)
  end if
  call compute_body_volumes(mesh, 3, plist, vof, stat, errmsg)

  open(newunit=u, file='stat_'//itoa(this_PE)//'.txt', status='replace', action='write')
  write(u,'(i0)') stat
  if (stat == 0) then
    write(u,'(i0)') size(vof,dim=1)
    do j = 1, size(vof,dim=1)
      write(u,'(es24.16)') vof(j,1)
    end do
  end if
  close(u)
  if (this_PE == IO_PE) then
    open(newunit=u, file='errmsg.txt', status='replace', action='write')
    if (allocated(errmsg)) then
      write(u,'(a)') 'ALLOCATED'
      write(u,'(a)') errmsg
    else
      write(u,'(a)') 'UNALLOCATED'
    end if
    close(u)
  end if
  call barrier()
  call halt_parallel_communication()

contains

  subroutine add_box(name, xlo, xhi)
    character(*), intent(in) :: name
    real(r8), intent(in) :: xlo, xhi
    b => plist%sublist(name)
    call b%set('type', 'box')
    call b%set('lower-corner', [xlo, -10.0_r8, -10.0_r8])
    call b%set('upper-corner', [xhi, 10.0_r8, 10.0_r8])
  end subroutine

  function itoa(i) result(r)
    integer, intent(in) :: i
    character(:), allocatable :: r
    character(16) :: buf
    write(buf,'(i0)') i
    r = trim(buf)
  end function

  subroutine barrier()
    logical :: dummy
    dummy = global_any(.false.)
  end subroutine

end program vof_err_driver
HARNESS_EOF


OUT="$SCRATCH/build"; mkdir -p "$OUT/pgw" "$OUT/obj" "$OUT/mod"
cat > "$OUT/pgw/CMakeLists.txt" <<EOC
cmake_minimum_required(VERSION 3.16)
project(pgwrap C Fortran)
set(ENABLE_MPI True)
find_package(MPI REQUIRED)
add_subdirectory("$PGS" pgslib)
EOC
echo "verify: building PGSLib"
cmake -S "$OUT/pgw" -B "$OUT/pg" -G Ninja -DCMAKE_C_COMPILER=gcc-11 -DCMAKE_Fortran_COMPILER=gfortran-11 \
  -DCMAKE_BUILD_TYPE=Release >"$OUT/pg-config.log" 2>&1 || { tail -30 "$OUT/pg-config.log"; fail "pgslib configure failed"; }
cmake --build "$OUT/pg" --parallel >"$OUT/pg-build.log" 2>&1 || { tail -30 "$OUT/pg-build.log"; fail "pgslib build failed"; }

export OMPI_FC=gfortran-11
FC=mpif90
FFLAGS="-O0 -g"
INC="-I$T/utilities -I$T/distributed_mesh -I$OUT/pg/pgslib/include -I/opt/truchas-tpl/lib -J$OUT/mod -I$OUT/mod"
FILES=(
"$STUBS/stub_tls.F90"
"$T/utilities/kinds.F90"
"$T/utilities/string_utilities.F90"
"$T/utilities/f08_intrinsics.F90"
"$T/utilities/sort_utilities.F90"
"$T/utilities/permutations.F90"
"$T/distributed_mesh/cell_topology.F90"
"$T/distributed_mesh/cell_geometry.F90"
"$T/physics/volume_tracking/near_zero_function.F90"
"$T/physics/volume_tracking/polygon_type.F90"
"$T/physics/volume_tracking/plane_type.F90"
"$T/physics/volume_tracking/pure_polyhedron_type.F90"
"$T/communication/parallel_info_module.F90"
"$T/communication/parallel_util_module.F90"
"$T/distributed_mesh/parallel_communication.F90"
"$STUBS/stub_mesh_a.F90"
"$T/setup/vof/body_class.F90"
"$T/setup/vof/background_body_type.F90"
"$T/setup/vof/box_body_type.F90"
"$STUBS/stub_mesh_b.F90"
"$T/setup/vof/body_identifier_type.F90"
"$T/setup/vof/compute_body_volumes_proc.F90"
"$STUBS/driver.F90"
)
echo "verify: compiling VOF initialization harness"
OBJS=()
i=0
for f in "${FILES[@]}"; do
  i=$((i+1)); o="$OUT/obj/$(printf %02d $i)_$(basename "${f%.*}").o"
  $FC -cpp -DGNU_COMPILER -DNDEBUG -ffree-line-length-none -fimplicit-none $FFLAGS $INC -c "$f" -o "$o" \
    >"$OUT/compile.log" 2>&1 || { tail -40 "$OUT/compile.log"; fail "compilation failed: $f"; }
  OBJS+=("$o")
done
$FC $FFLAGS -o "$OUT/vof_err_driver" "${OBJS[@]}" "$OUT/pg/pgslib/src/interface/libpgslib_fe.a" \
  "$OUT/pg/pgslib/src/par-src/libpgslib-par.a" -L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib \
  -lpetaca -lyajl -llapack -lblas >"$OUT/link.log" 2>&1 || { tail -40 "$OUT/link.log"; fail "link failed"; }

MPIRUN=(mpirun --oversubscribe)
[[ $(id -u) -eq 0 ]] && MPIRUN+=(--allow-run-as-root)
export OMPI_MCA_btl=self,vader
export OMPI_MCA_btl_vader_single_copy_mechanism=none

MSG="Input bodies do not cover the entire domain."
NFAIL=0

# run_case <mode> <np> <failing ranks...>
run_case() {
  local mode=$1 np=$2; shift 2
  local failing=("$@")
  local label="mode=$mode np=$np failing=[${failing[*]}]"
  local d="$SCRATCH/run_${mode}_${np}_$(IFS=_; echo "${failing[*]:-none}")"
  mkdir -p "$d"
  local rc=0 before=$NFAIL
  (cd "$d" && timeout 120 "${MPIRUN[@]}" -n "$np" "$OUT/vof_err_driver" "$mode" "${failing[@]}" >run.log 2>&1) || rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "verify: [$label] run terminated abnormally (rc=$rc)"; tail -15 "$d/run.log" | sed 's/^/    /'
    NFAIL=$((NFAIL+1)); return
  fi
  python3 - "$d" "$np" "$MSG" "${failing[@]}" <<'PYEOF' || NFAIL=$((NFAIL+1))
import sys, os, re
d, np, msg = sys.argv[1], int(sys.argv[2]), sys.argv[3]
failing = set(int(x) for x in sys.argv[4:])
label = "np=%d failing=%s" % (np, sorted(failing))
ok = True
def bad(s):
    global ok
    ok = False
    print("verify: [%s] %s" % (label, s))
stats = {}
for r in range(1, np+1):
    p = os.path.join(d, "stat_%d.txt" % r)
    if not os.path.exists(p):
        bad("rank %d produced no result" % r); continue
    lines = open(p).read().split()
    stats[r] = (int(lines[0]), lines[1:])
if not ok:
    sys.exit(1)
if not failing:
    for r, (st, rest) in stats.items():
        if st != 0:
            bad("rank %d returned stat=%d but no rank failed" % (r, st))
        else:
            n = int(rest[0]); vals = [float(x) for x in rest[1:1+n]]
            if n != 2 or abs(vals[0]-0.5) > 1e-8 or abs(vals[1]-0.5) > 1e-8:
                bad("rank %d unexpected volumes %s" % (r, vals))
    sys.exit(0 if ok else 1)
for r, (st, rest) in stats.items():
    if st == 0:
        bad("rank %d returned stat=0 although rank(s) %s failed (all ranks must return nonzero)" % (r, sorted(failing)))
p = os.path.join(d, "errmsg.txt")
if not os.path.exists(p):
    bad("IO rank wrote no error message"); sys.exit(1)
txt = open(p).read()
head, _, body = txt.partition("\n")
if head.strip() != "ALLOCATED":
    bad("error message not allocated on the IO rank"); sys.exit(1)
for r in range(1, np+1):
    pat = re.compile(r"\brank\s+%d\b" % r, re.IGNORECASE)
    lines = [l for l in body.splitlines() if pat.search(l)]
    if r in failing:
        if not any(msg in l for l in lines):
            bad("consolidated message lacks a line attributing %r to rank %d:\n%s" % (msg, r, body))
    else:
        if lines:
            bad("consolidated message attributes an error to rank %d which did not fail:\n%s" % (r, body))
sys.exit(0 if ok else 1)
PYEOF
  [[ $NFAIL -eq $before ]] && echo "verify: [$label] ok"
  return 0
}

for mode in fresh stale; do
  run_case $mode 2
  run_case $mode 2 2
  run_case $mode 2 1
  run_case $mode 3 2
  run_case $mode 4 2 4
  run_case $mode 4 1 3
  run_case $mode 3 1 2 3
done

if [[ $NFAIL -ne 0 ]]; then
  echo "verify: $NFAIL case(s) failed"
  echo FAIL
  exit 1
fi
echo PASS
