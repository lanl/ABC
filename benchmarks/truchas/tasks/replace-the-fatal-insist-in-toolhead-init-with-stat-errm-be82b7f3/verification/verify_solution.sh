#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

[[ -f "$SRC/CMakeLists.txt" ]] || fail "no Truchas tree at $SRC"
AM="$SRC/src/truchas/physics/additive_manufacturing"
[[ -f "$AM/Test/test_toolhead_type.F90" ]] || fail "unit test source missing"

# Stub Chaco library (the TPL prefix in this image lacks one; not needed here).
mkdir -p "$SCRATCH/chaco/lib"
cat > "$SCRATCH/chaco/stub.c" <<'CEOF'
int interface(void) { return 1; }
CEOF
gcc-11 -shared -fPIC -o "$SCRATCH/chaco/lib/libchaco.so" "$SCRATCH/chaco/stub.c" || fail "stub chaco build failed"

export CHACO_ROOT="$SCRATCH/chaco"
export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
B="$TRUCHAS_BUILD_DIR"

/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -20 "$SCRATCH/configure.log"; fail "configure failed"; }

# Full library link is known to fail in unrelated modules in this image
# (TPL petaca version mismatch); keep going and use the objects that compile.
/opt/truchas-tools/build-truchas.sh --target truchas -- -k 0 > "$SCRATCH/build.log" 2>&1 || true

OBJDIR="$B/src/truchas/CMakeFiles/truchas.dir"
for o in physics/additive_manufacturing/toolhead_type.F90.o \
         physics/additive_manufacturing/toolhead_namelist.F90.o \
         physics/additive_manufacturing/toolhead_driver.F90.o \
         toolpath/toolpath_driver.F90.o; do
  [[ -f "$OBJDIR/$o" ]] || { grep -A12 "^FAILED: .*additive_manufacturing" "$SCRATCH/build.log" | head -60; fail "object not built: $o"; }
done

find "$OBJDIR" -name '*.o' > "$SCRATCH/objs.txt"
ar rcs "$SCRATCH/libtruchas_part.a" $(cat "$SCRATCH/objs.txt") || fail "archive failed"

T=/opt/truchas-tpl/lib
FFLAGS=(-cpp -O1 -ffree-line-length-none -fimplicit-none -I"$B/modules" -I"$T"
        -I/usr/lib/x86_64-linux-gnu/openmpi/lib -I/usr/lib/x86_64-linux-gnu/fortran/gfortran-mod-15/openmpi
        -I"$SRC/src/truchas/utilities")
LIBS=(-Wl,--start-group "$SCRATCH/libtruchas_part.a" -Wl,--end-group
      -L/usr/lib/x86_64-linux-gnu/openmpi/lib/fortran/gfortran -L/usr/lib/x86_64-linux-gnu/openmpi/lib
      -Wl,-rpath,"$T:$SCRATCH/chaco/lib:/usr/lib/x86_64-linux-gnu/openmpi/lib" -L"$T"
      "$T/libexodus.so" "$T/libnetcdf.so" "$T/libHYPRE.so" -lpetaca -lyajl
      "$T/libtruchas-hdf5_hl.so.310.0.4" "$T/libtruchas-hdf5.so.311.3.0"
      "$SCRATCH/chaco/lib/libchaco.so" -lmetis -lscorpio
      -lmpi_usempif08 -lmpi_usempi_ignore_tkr -lmpi_mpifh -lmpi -llapack -lblas -lz -ldl -lm)

# 1. The repository's own toolhead unit test must build and pass.
mkdir -p "$SCRATCH/ut" && cd "$SCRATCH/ut"
gfortran-11 "${FFLAGS[@]}" "$AM/Test/test_toolhead_type.F90" "${LIBS[@]}" -o test_toolhead_type \
  > build.log 2>&1 || { tail -30 build.log; fail "repository unit test does not compile/link"; }
timeout 120 ./test_toolhead_type > run.log 2>&1
rc=$?
cat run.log
[[ $rc -eq 0 ]] || fail "repository unit test test_toolhead_type failed (rc=$rc)"

# 2. Hidden checks of the new init error-reporting interface.
mkdir -p "$SCRATCH/hid" && cd "$SCRATCH/hid"
cat > hidden_toolhead.F90 <<'FEOF'
program hidden_toolhead
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parameter_list_type
  use toolhead_type
  use toolpath_driver, only: tp_fac
  implicit none
  integer :: nfail = 0
  type(parameter_list), pointer :: plist

  plist => tp_fac%toolpath_plist('hidden_good_tp')
  call plist%set('command-string', '[["setflag",0],["dwell",2],["clrflag",0],["dwell",2]]')

  call case_good
  call case_unknown
  call case_missing
  call case_good_after

  if (nfail == 0) then
    write(*,'(a)') 'HIDDEN_ALL_OK'
  else
    write(*,'(a,i0)') 'HIDDEN_FAILURES=', nfail
  end if

contains

  subroutine fill_laser(params)
    type(parameter_list), intent(inout) :: params
    type(parameter_list), pointer :: lp
    call params%set('laser-time-constant', 0.5_r8)
    call params%set('laser-direction', [0.0_r8, 0.0_r8, 1.0_r8])
    lp => params%sublist('laser')
    call lp%set('type', 'gaussian')
    call lp%set('power', 2*3.141592653589793_r8)
    call lp%set('sigma', 1.0_r8)
  end subroutine

  subroutine case_good
    type(parameter_list) :: params
    type(toolhead) :: head
    integer :: stat
    character(:), allocatable :: errmsg
    call params%set('toolpath', 'hidden_good_tp')
    call fill_laser(params)
    stat = -999
    call head%init(params, stat, errmsg)
    if (stat /= 0) then
      write(*,'(a)') 'CHECK good: FAIL (nonzero stat for valid params)'
      nfail = nfail + 1
    else
      call head%set_initial_state(0.0_r8)
      write(*,'(a)') 'CHECK good: ok'
    end if
  end subroutine

  subroutine case_unknown
    type(parameter_list) :: params
    type(toolhead) :: head
    integer :: stat
    character(:), allocatable :: errmsg
    call params%set('toolpath', 'zzq_no_such_path_7')
    call fill_laser(params)
    stat = 0
    call head%init(params, stat, errmsg)
    if (stat == 0) then
      write(*,'(a)') 'CHECK unknown: FAIL (stat == 0)'
      nfail = nfail + 1
    else if (.not.allocated(errmsg)) then
      write(*,'(a)') 'CHECK unknown: FAIL (errmsg not allocated)'
      nfail = nfail + 1
    else if (len_trim(errmsg) == 0) then
      write(*,'(a)') 'CHECK unknown: FAIL (errmsg empty)'
      nfail = nfail + 1
    else if (index(errmsg, 'zzq_no_such_path_7') == 0) then
      write(*,'(a)') 'CHECK unknown: FAIL (underlying message not included): ' // errmsg
      nfail = nfail + 1
    else
      write(*,'(a)') 'CHECK unknown: ok: ' // errmsg
    end if
  end subroutine

  subroutine case_missing
    type(parameter_list) :: params
    type(toolhead) :: head
    integer :: stat
    character(:), allocatable :: errmsg
    call fill_laser(params)
    stat = 0
    call head%init(params, stat, errmsg)
    if (stat == 0) then
      write(*,'(a)') 'CHECK missing: FAIL (stat == 0)'
      nfail = nfail + 1
    else if (.not.allocated(errmsg)) then
      write(*,'(a)') 'CHECK missing: FAIL (errmsg not allocated)'
      nfail = nfail + 1
    else if (len_trim(errmsg) == 0) then
      write(*,'(a)') 'CHECK missing: FAIL (errmsg empty)'
      nfail = nfail + 1
    else
      write(*,'(a)') 'CHECK missing: ok: ' // errmsg
    end if
  end subroutine

  subroutine case_good_after
    type(parameter_list) :: params
    type(toolhead) :: head
    integer :: stat
    character(:), allocatable :: errmsg
    errmsg = 'stale'
    call params%set('toolpath', 'hidden_good_tp')
    call fill_laser(params)
    stat = -999
    call head%init(params, stat, errmsg)
    if (stat /= 0) then
      write(*,'(a)') 'CHECK good_after: FAIL (nonzero stat for valid params)'
      nfail = nfail + 1
    else
      write(*,'(a)') 'CHECK good_after: ok'
    end if
  end subroutine

end program
FEOF
gfortran-11 "${FFLAGS[@]}" hidden_toolhead.F90 "${LIBS[@]}" -o hidden_toolhead > build.log 2>&1 \
  || { tail -30 build.log; fail "hidden test does not compile against toolhead%init(params, stat, errmsg)"; }
timeout 120 ./hidden_toolhead > run.log 2>&1
rc=$?
cat run.log
[[ $rc -eq 0 ]] || fail "hidden test terminated abnormally (rc=$rc)"
grep -qx 'HIDDEN_ALL_OK' run.log || fail "hidden checks failed"

echo PASS
