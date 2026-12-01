#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "VERIFY: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no Fortran compiler"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
UTIL="$SRC/src/truchas/utilities"
[[ -d $UTIL ]] || fail "utilities directory not found"

find_module() {
  local name=$1
  grep -rliE --include='*.F90' --include='*.f90' \
    -e "^[[:space:]]*module[[:space:]]+${name}([[:space:]]|!|\$)" "$SRC/src" 2>/dev/null \
    | grep -v '/[Tt]ests\?/' | sort | head -1 || true
}

TSS_FILE=$(find_module time_step_sync_type)
SEQ_FILE=$(find_module simulation_event_queue)
[[ -n $TSS_FILE ]] || fail "module time_step_sync_type not found"
[[ -n $SEQ_FILE ]] || fail "module simulation_event_queue not found"
echo "VERIFY: time_step_sync_type in ${TSS_FILE#$SRC/}"
echo "VERIFY: simulation_event_queue in ${SEQ_FILE#$SRC/}"

cd "$SCRATCH"
mkdir mods
cat > stubs.F90 <<'EOF_STUBS'
module parallel_communication
  use kinds, only: r8
  implicit none
  private
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1, delta_IOP = 1
  logical, public, save :: is_IOP = .true.
  public :: broadcast, global_any, global_all, global_sum, global_minval, global_maxval
  interface broadcast
    module procedure bc_l0, bc_i0, bc_r0, bc_s0, bc_c0, bc_l1, bc_i1, bc_r1, bc_s1, bc_c1
  end interface
  interface global_sum
    module procedure gs_i0, gs_r0
  end interface
  interface global_minval
    module procedure gmin_r1
  end interface
  interface global_maxval
    module procedure gmax_r1
  end interface
contains
  subroutine bc_l0(x); logical, intent(inout) :: x; end subroutine
  subroutine bc_i0(x); integer, intent(inout) :: x; end subroutine
  subroutine bc_r0(x); real(r8), intent(inout) :: x; end subroutine
  subroutine bc_s0(x); real, intent(inout) :: x; end subroutine
  subroutine bc_c0(x); character(*), intent(inout) :: x; end subroutine
  subroutine bc_l1(x); logical, intent(inout) :: x(:); end subroutine
  subroutine bc_i1(x); integer, intent(inout) :: x(:); end subroutine
  subroutine bc_r1(x); real(r8), intent(inout) :: x(:); end subroutine
  subroutine bc_s1(x); real, intent(inout) :: x(:); end subroutine
  subroutine bc_c1(x); character(*), intent(inout) :: x(:); end subroutine
  logical function global_any(x); logical, intent(in) :: x; global_any = x; end function
  logical function global_all(x); logical, intent(in) :: x; global_all = x; end function
  integer function gs_i0(x); integer, intent(in) :: x; gs_i0 = x; end function
  real(r8) function gs_r0(x); real(r8), intent(in) :: x; gs_r0 = x; end function
  real(r8) function gmin_r1(x); real(r8), intent(in) :: x(:); gmin_r1 = minval(x); end function
  real(r8) function gmax_r1(x); real(r8), intent(in) :: x(:); gmax_r1 = maxval(x); end function
end module parallel_communication

module truchas_logging_services
  implicit none
  private
  public :: TLS_initialize, TLS_finalize, TLS_set_verbosity, TLS_logging_unit
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP, TLS_panic, TLS_debug
  type, public :: verb_level
    private
    integer :: level
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  type(verb_level), save, public :: TLS_verbosity = TLS_VERB_NORMAL
  interface TLS_info
    module procedure info_s, info_a, info_adv
  end interface
  interface TLS_warn
    module procedure warn_s, warn_a
  end interface
  interface TLS_error
    module procedure err_s, err_a
  end interface
contains
  subroutine TLS_initialize; end subroutine
  subroutine TLS_finalize; end subroutine
  subroutine TLS_set_verbosity(v); type(verb_level), intent(in) :: v; end subroutine
  integer function TLS_logging_unit(); TLS_logging_unit = 6; end function
  subroutine info_s(m, verbosity); character(*), intent(in) :: m; type(verb_level), intent(in), optional :: verbosity
    write(*,'(2a)') 'INFO: ', m; end subroutine
  subroutine info_a(m, verbosity); character(*), intent(in) :: m(:); type(verb_level), intent(in), optional :: verbosity
    integer :: i; do i=1,size(m); write(*,'(2a)') 'INFO: ', trim(m(i)); end do; end subroutine
  subroutine info_adv(m, advance, verbosity); character(*), intent(in) :: m; logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
    write(*,'(2a)') 'INFO: ', m; end subroutine
  subroutine warn_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'WARN: ', m; end subroutine
  subroutine warn_a(m); character(*), intent(in) :: m(:); write(*,'(a)') 'WARN: '; end subroutine
  subroutine err_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'ERROR: ', m; end subroutine
  subroutine err_a(m); character(*), intent(in) :: m(:); write(*,'(a)') 'ERROR: '; end subroutine
  subroutine TLS_fatal(m)
    character(*), intent(in) :: m
    write(*,'(2a)') 'VERIFY_TLS_FATAL: ', m
    flush(6)
    error stop 77
  end subroutine
  subroutine TLS_fatal_if_any(errc, m); logical, intent(in) :: errc; character(*), intent(in) :: m
    if (errc) call TLS_fatal(m); end subroutine
  subroutine TLS_fatal_if_IOP(errc, m); logical, intent(in) :: errc; character(*), intent(in) :: m
    if (errc) call TLS_fatal(m); end subroutine
  subroutine TLS_exit; stop; end subroutine
  subroutine TLS_panic(m); character(*), intent(in) :: m; write(*,*) 'PANIC ', m; error stop 78; end subroutine
  subroutine TLS_debug(m); character(*), intent(in) :: m; write(*,*) m; end subroutine
end module truchas_logging_services

subroutine f90_assert(file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'VERIFY_ASSERT_FAILED: ', file, ':', line
  error stop 79
end subroutine
EOF_STUBS
cat > tss_test.f90 <<'EOF_TSS'
program tss_test
  use kinds, only: r8
  use time_step_sync_type
  implicit none
  integer :: nfail = 0, ncase = 0, nskip = 0
  integer, parameter :: NLIST(6) = [1, 2, 3, 4, 5, 6]
  integer :: j
  call test_far()
  call test_n1()
  do j = 2, size(NLIST)
    call test_constant(NLIST(j))
  end do
  call test_ratio5()
  do j = 1, size(NLIST)
    call test_varying(NLIST(j))
  end do
  write(*,'(a,i0,a,i0,a,i0)') 'CASES ', ncase, ' SKIPPED ', nskip, ' FAILURES ', nfail
  if (nfail == 0) write(*,'(a)') 'TSS_ALL_OK'
contains

  logical function ref_hangs(n, a)
    integer, intent(in) :: n
    real(r8), intent(in) :: a
    real(r8) :: r, f, s
    integer :: k, it
    ref_hangs = .false.
    if (n < 3) return
    r = 1 + 2*(a-n)/(n*(n+1))
    do it = 1, 100
      f = r
      do k = 2, n
        f = r*(1 + f)
      end do
      if (abs(f-a) <= 2*spacing(f)) return
      s = n
      do k = n-1, 1, -1
        s = k + r*s
      end do
      r = r + (a-f)/s
    end do
    ref_hangs = .true.
  end function

  logical function risky(n, tstar, t, h0, h1)
    integer, intent(in) :: n
    real(r8), intent(in) :: tstar, t, h0, h1
    real(r8) :: a0, a1
    integer :: n0, n1
    a0 = (tstar - t)/h0; n0 = ceiling(a0)
    a1 = (tstar - t)/h1; n1 = ceiling(a1)
    risky = .false.
    if (n0 <= n) risky = risky .or. ref_hangs(n0, a0)
    if (n1 <= n) risky = risky .or. ref_hangs(n1, a1)
    if (risky) nskip = nskip + 1
  end function

  subroutine fail(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    if (nfail <= 30) write(*,'(2a)') 'TSS_FAIL: ', msg
  end subroutine

  real(r8) function rnd(state)
    integer(8), intent(inout) :: state
    state = modulo(state*48271_8, 2147483647_8)
    rnd = real(state, r8) / 2147483647.0_r8
  end function

  real(r8) function ratio(n, a) result(r)
    integer, intent(in) :: n
    real(r8), intent(in) :: a
    real(r8) :: lo, hi, f
    integer :: it, k
    lo = 0; hi = 2
    do it = 1, 200
      r = 0.5_r8*(lo+hi)
      f = 0
      do k = 1, n
        f = r*(1+f)
      end do
      if (f > a) then
        hi = r
      else
        lo = r
      end if
    end do
    r = 0.5_r8*(lo+hi)
  end function

  !! Far from the target: result must be exactly t0+h1.
  subroutine test_far()
    type(time_step_sync) :: ts
    integer :: k, jn, n
    integer(8) :: s
    real(r8) :: tstar, t0, h0, h1, t1
    s = 12345_8
    do jn = 1, size(NLIST)
      n = NLIST(jn)
      ts = time_step_sync(n)
      do k = 1, 400
        h0 = 10.0_r8**(-4 + 7*rnd(s))
        h1 = h0 * (0.2_r8 + 4.8_r8*rnd(s))
        t0 = -5.0_r8 + 100.0_r8*rnd(s)
        tstar = t0 + (n + 0.5_r8 + 50*rnd(s)) * max(h0, h1)
        if (.not.(tstar - t0 > (n+0.25_r8)*max(h0,h1))) cycle
        ncase = ncase + 1
        t1 = ts%next_time(tstar, t0, h0, h1)
        if (t1 /= t0 + h1) call fail('far-from-target call did not return exactly t0+h1')
      end do
    end do
  end subroutine

  !! N=1: tstar exactly if within reach of h1, otherwise t0+h1.
  subroutine test_n1()
    type(time_step_sync) :: ts
    integer :: k
    integer(8) :: s
    real(r8) :: tstar, t0, h0, h1, t1, a
    s = 777_8
    ts = time_step_sync(1)
    do k = 1, 400
      h0 = 10.0_r8**(-3 + 5*rnd(s))
      h1 = h0 * (0.3_r8 + 3*rnd(s))
      t0 = 10*rnd(s)
      a = 0.05_r8 + 3*rnd(s)
      if (abs(a - 1) < 0.05_r8) cycle
      if (abs(h0/h1*a - 1) < 0.05_r8) cycle
      tstar = t0 + a*h1
      if (.not.(tstar > t0)) cycle
      ncase = ncase + 1
      t1 = ts%next_time(tstar, t0, h0, h1)
      if (a < 1) then
        if (t1 /= tstar) call fail('N=1: target within h1 but result is not exactly tstar')
      else
        if (t1 /= t0 + h1) call fail('N=1: target beyond h1 but result is not exactly t0+h1')
      end if
    end do
  end subroutine

  !! Constant proposed step h: unadjusted until window, then geometric braking,
  !! exact landing in the naive number of steps.
  subroutine test_constant(n)
    integer, intent(in) :: n
    type(time_step_sync) :: ts
    integer :: k, m, nb, kb, nsteps, nexpect
    integer(8) :: s
    real(r8) :: h, tstar, t, t1, h0, a, r, frac, tstart, hexp
    logical :: braking, bad
    character(240) :: msg
    s = 4242_8 + n
    ts = time_step_sync(n)
    do k = 1, 300
      h = 10.0_r8**(-3 + 6*rnd(s))
      m = n + 1 + int(40*rnd(s))
      frac = 0.1_r8 + 0.8_r8*rnd(s)
      tstar = 0.5_r8 + 1000*rnd(s)
      t = tstar - (m - 1 + frac)*h
      if (.not.(t < tstar)) cycle
      tstart = t
      nexpect = ceiling((tstar - tstart)/h)
      ncase = ncase + 1
      h0 = h
      braking = .false.
      nsteps = 0; bad = .false.; kb = 0; nb = 0; r = 1
      do while (t < tstar)
        a = (tstar - t)/h
        if (.not.braking) then
          if (a > n) then
            t1 = ts%next_time(tstar, t, h0, h)
            nsteps = nsteps + 1
            if (t1 /= t + h) then
              write(msg,'(a,i0,a,f8.4)') 'N=', n, &
                  ': expected unadjusted step (exactly t0+h1) when (tstar-t0)/h = ', a
              call fail(trim(msg)); bad = .true.; exit
            end if
            h0 = t1 - t; t = t1
            cycle
          else
            braking = .true.
            nb = ceiling(a)
            r = ratio(nb, a)
            kb = 0
          end if
        end if
        if (risky(n, tstar, t, h0, h)) then
          bad = .true.; exit
        end if
        t1 = ts%next_time(tstar, t, h0, h)
        nsteps = nsteps + 1
        kb = kb + 1
        if (.not.(t1 > t)) then
          call fail('non-positive step'); bad = .true.; exit
        end if
        if (t1 > tstar) then
          call fail('step overshoots tstar'); bad = .true.; exit
        end if
        if (t1 - t > h + 4*spacing(abs(t1))) then
          call fail('step exceeds proposed h1'); bad = .true.; exit
        end if
        if (kb < nb) then
          hexp = h * r**kb
          if (abs((t1 - t) - hexp) > 1.0e-9_r8*h) then
            write(msg,'(a,i0,a,i0,a,i0,a,es14.6,a,es14.6)') 'N=', n, ': braked step ', kb, ' of ', nb, &
                ' has relative size ', (t1-t)/h, ', expected ', hexp/h
            call fail(trim(msg)); bad = .true.; exit
          end if
        else if (kb == nb) then
          if (t1 /= tstar) then
            call fail('final braked step did not return exactly tstar'); bad = .true.; exit
          end if
        end if
        h0 = t1 - t; t = t1
        if (nsteps > 100000) then
          call fail('too many steps'); bad = .true.; exit
        end if
      end do
      if (bad) cycle
      if (t /= tstar) then
        call fail('constant-h sequence did not land exactly on tstar'); cycle
      end if
      if (nsteps /= nexpect) then
        write(msg,'(a,i0,a,i0,a,i0)') 'N=', n, ': reached tstar in ', nsteps, ' steps; expected ', nexpect
        call fail(trim(msg))
      end if
    end do
  end subroutine

  !! Extreme case for N=5: TSTAR-T0 = 4h + small; ratio ~0.89 per step.
  subroutine test_ratio5()
    type(time_step_sync) :: ts
    real(r8) :: h, t, tstar, t1, h0, rmin
    integer :: i
    ts = time_step_sync(5)
    h = 0.1_r8; tstar = 3.0_r8
    t = tstar - (4.0_r8 + 1.0e-6_r8)*h
    h0 = h; rmin = 2
    ncase = ncase + 1
    do i = 1, 5
      if (risky(5, tstar, t, h0, h)) return
      t1 = ts%next_time(tstar, t, h0, h)
      rmin = min(rmin, (t1 - t)/h0)
      h0 = t1 - t; t = t1
      if (t >= tstar) exit
    end do
    if (t /= tstar) then
      call fail('N=5 extreme case: did not land exactly on tstar in 5 steps')
    else if (i /= 5) then
      call fail('N=5 extreme case: did not take 5 steps')
    else if (abs(rmin - ratio(5, 4.0_r8 + 1.0e-6_r8)) > 1.0e-6_r8) then
      call fail('N=5 extreme case: braking ratio incorrect')
    end if
  end subroutine

  !! Varying proposals: invariants only.
  subroutine test_varying(n)
    integer, intent(in) :: n
    type(time_step_sync) :: ts
    integer :: k, nsteps
    integer(8) :: s
    real(r8) :: h, tstar, t, t1, h0, h1, g
    logical :: bad
    s = 99_8 + 17*n
    ts = time_step_sync(n)
    do k = 1, 300
      h = 10.0_r8**(-3 + 5*rnd(s))
      tstar = 1.0_r8 + 100*rnd(s)
      t = tstar - (2 + 60*rnd(s))*h
      h0 = h; h1 = h
      nsteps = 0; bad = .false.
      ncase = ncase + 1
      do while (t < tstar)
        g = rnd(s)
        select case (mod(k,3))
        case (0); h1 = min(max(h1 * (0.6_r8 + 1.0_r8*g), 0.1_r8*h), 4*h)
        case (1); h1 = min(h1*1.3_r8, 4*h)
        case (2); h1 = h * (0.25_r8 + 2*g)
        end select
        if (risky(n, tstar, t, h0, h1)) then
          bad = .true.; exit
        end if
        t1 = ts%next_time(tstar, t, h0, h1)
        nsteps = nsteps + 1
        if (tstar - t > (n + 0.25_r8)*max(h0,h1)) then
          if (t1 /= t + h1) then
            call fail('varying: far call did not return exactly t0+h1'); bad=.true.; exit
          end if
        end if
        if (.not.(t1 > t)) then
          call fail('varying: non-positive step'); bad=.true.; exit
        end if
        if (t1 > tstar) then
          call fail('varying: overshoot of tstar'); bad=.true.; exit
        end if
        if (t1 - t > h1 + 4*spacing(abs(t1))) then
          call fail('varying: step exceeds h1'); bad=.true.; exit
        end if
        h0 = t1 - t; t = t1
        if (nsteps > 100000) then
          call fail('varying: too many steps'); bad=.true.; exit
        end if
      end do
      if (bad) cycle
      if (t /= tstar) call fail('varying: did not land exactly on tstar')
    end do
  end subroutine

end program
EOF_TSS
cat > seq_test.f90 <<'EOF_SEQ'
program seq_test
  use kinds, only: r8
  use simulation_event_queue
  implicit none
  character(512) :: file, mode, arg
  real(r8) :: t0, dl, dn
  integer :: lun, n, i, ios
  type(sim_event), pointer :: e
  call get_command_argument(1, file)
  call get_command_argument(2, mode)
  open(newunit=lun, file=trim(file), status='old', action='read', iostat=ios)
  if (ios /= 0) then
    write(*,'(a)') 'SEQ_CANNOT_OPEN'
    stop 3
  end if
  call read_simulation_control_namelist(lun)
  write(*,'(a)') 'SEQ_READ_DONE'
  select case (trim(mode))
  case ('walk')
    call get_command_argument(3, arg); read(arg,*) t0
    call get_command_argument(4, arg); read(arg,*) dl
    call get_command_argument(5, arg); read(arg,*) dn
    e => next_event(t0)
    n = 0
    do while (associated(e))
      n = n + 1
      write(*,'(a,i0,1x,es24.16e3,1x,es24.16e3)') 'SEQ_EVENT ', n, e%time(), e%init_dt(dl, dn)
      e => next_event()
      if (n > 1000) exit
    end do
    write(*,'(a,i0)') 'SEQ_COUNT ', n
  end select
  close(lun)
end program
EOF_SEQ

FFLAGS=(-cpp -DM64 -O1 -ffree-line-length-none -I"$UTIL" -I"$TPL/lib" -Jmods -Imods)
LIBS=(-L"$TPL/lib" -lpetaca -Wl,-rpath,"$TPL/lib")
objs=()
compile() {
  local f=$1 o
  o=$(basename "$f").o
  "$FC" "${FFLAGS[@]}" -c "$f" -o "$o" > "$o.log" 2>&1 || { cat "$o.log"; fail "compilation failed: ${f#$SRC/}"; }
  objs+=("$o")
}
for m in kinds string_utilities input_utilities sort_module; do
  compile "$UTIL/$m.F90"
done
compile stubs.F90
compile "$TSS_FILE"
compile "$SEQ_FILE"

"$FC" "${FFLAGS[@]}" tss_test.f90 "${objs[@]}" "${LIBS[@]}" -o tss_test > tss_link.log 2>&1 || { cat tss_link.log; fail "could not build time_step_sync test driver (interface mismatch?)"; }
"$FC" "${FFLAGS[@]}" seq_test.f90 "${objs[@]}" "${LIBS[@]}" -o seq_test > seq_link.log 2>&1 || { cat seq_link.log; fail "could not build event queue test driver (interface mismatch?)"; }

# ---------------- time_step_sync ----------------
set +e
timeout 120 ./tss_test > tss.out 2>&1
rc=$?
set -e
cat tss.out | head -40
[[ $rc -eq 0 ]] || fail "time_step_sync test driver exited with status $rc"
grep -qx 'TSS_ALL_OK' tss.out || fail "time_step_sync checks failed"

# ---------------- simulation_event_queue ----------------
cat > v1.inp <<'EOF'
&MESH
  mesh_file = 'foo.g'
/
&OUTPUTS
  output_t = 0.0, 4.0
  output_dt = 1.0
/
&SIMULATION_CONTROL
  phase_start_times = 3.0, 1.0, 2.5
  phase_init_dt = 0.01
/
EOF
cat > v2.inp <<'EOF'
&PHYSICS
  heat_transport = .true.
/
 &simulation_control
   PHASE_INIT_DT_FACTOR = 0.5,
   PHASE_START_TIMES = 7.25, 0.125, 40.0, 12.0
 /
&PROBE
  probe_name = 'x'
/
EOF
cat > v3.inp <<'EOF'
&MESH
  mesh_file = 'foo.g'
/
&PHYSICS
  heat_transport = .true.
/
EOF
cat > v4.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 5.0e-3
  phase_init_dt_factor = 2.0
/
EOF
cat > e1.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0, 2.0
  phase_init_dt = 1.0e-3
  phase_init_dt_factor = 2.0
/
EOF
cat > e2.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0, 2.0
/
EOF
cat > e3.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt = 0.0
/
EOF
cat > e4.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt_factor = -1.0
/
EOF
cat > e5.inp <<'EOF'
&SIMULATION_CONTROL
  phase_init_dt = 1.0e-2
/
EOF
cat > e6.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt = 1.0e-2
  no_such_variable = 3
/
EOF
cat > e7.inp <<'EOF'
&SIMULATION_CONTROL
  phase_start_times = 1.0
  phase_init_dt = -5.0
/
EOF

run_walk() { # name t0 dt_last dt_next
  set +e
  timeout 60 ./seq_test "$1.inp" walk "$2" "$3" "$4" > "$1.$2.out" 2>&1
  local rc=$?
  set -e
  echo "$rc" > "$1.$2.rc"
}

run_walk v1 0.0 0.2 7.0
run_walk v1 1.0 0.2 7.0
run_walk v1 10.0 0.2 7.0
run_walk v2 -1.0 0.2 7.0
run_walk v2 7.25 3.0 7.0
run_walk v3 0.0 0.2 7.0
run_walk v4 0.0 1.5e-4 9.0
for e in e1 e2 e3 e4 e5 e6 e7; do run_walk $e 0.0 0.2 7.0; done

python3 - <<'PY' || fail "event queue checks failed"
import sys

def load(name, t0):
    out = open(f"{name}.{t0}.out", errors="replace").read()
    rc = int(open(f"{name}.{t0}.rc").read().strip())
    return out, rc

def events(out):
    ev = []
    for line in out.splitlines():
        p = line.split()
        if len(p) == 4 and p[0] == "SEQ_EVENT":
            ev.append((float(p[2]), float(p[3])))
    return ev

def close(a, b):
    return abs(a - b) <= 1e-14 * max(1.0, abs(b))

ok = True
def check_valid(name, t0, exp):
    global ok
    out, rc = load(name, t0)
    if rc != 0 or "SEQ_READ_DONE" not in out or "SEQ_COUNT" not in out:
        print(f"VERIFY: valid input {name} (t={t0}) did not complete normally (rc={rc})")
        print(out[-2000:]); ok = False; return
    ev = events(out)
    if len(ev) != len(exp) or not all(close(a[0], b[0]) and close(a[1], b[1]) for a, b in zip(ev, exp)):
        print(f"VERIFY: {name} next_event({t0}) walk: got {ev}, expected {exp}")
        ok = False

check_valid("v1", "0.0", [(1.0, 0.01), (2.5, 0.01), (3.0, 0.01)])
check_valid("v1", "1.0", [(2.5, 0.01), (3.0, 0.01)])
check_valid("v1", "10.0", [])
check_valid("v2", "-1.0", [(0.125, 0.1), (7.25, 0.1), (12.0, 0.1), (40.0, 0.1)])
check_valid("v2", "7.25", [(12.0, 1.5), (40.0, 1.5)])
check_valid("v3", "0.0", [])
check_valid("v4", "0.0", [(5.0e-3, 3.0e-4)])

for e in ["e1", "e2", "e3", "e4", "e5", "e6", "e7"]:
    out, rc = load(e, "0.0")
    if rc == 0 or "VERIFY_TLS_FATAL" not in out or "SEQ_READ_DONE" in out:
        print(f"VERIFY: invalid input {e} was not rejected through TLS_fatal (rc={rc})")
        print(out[-1500:]); ok = False

sys.exit(0 if ok else 1)
PY

echo "VERIFY: all checks passed"
echo PASS
