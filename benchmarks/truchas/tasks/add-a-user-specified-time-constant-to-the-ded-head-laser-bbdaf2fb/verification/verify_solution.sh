#!/bin/bash
# Hidden verifier: DED_HEAD laser power time constant.
# Compiles the toolpath / additive-manufacturing modules of the solver's tree
# standalone (gfortran + prebuilt petaca/yajl from $TRUCHAS_TPL_DIR) together
# with hidden unit-test drivers, and checks the exponential fade behaviour.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Accept either the repo root or a parent containing truchas/
if [[ -d "$SRC/src/truchas" ]]; then
  TSRC="$SRC/src/truchas"
elif [[ -d "$SRC/truchas/src/truchas" ]]; then
  TSRC="$SRC/truchas/src/truchas"
else
  fail "cannot locate src/truchas under $SRC"
fi
[[ -f "$TSRC/utilities/f90_assert.fpp" ]] || fail "missing f90_assert.fpp"

FC=""
for c in gfortran-11 gfortran; do command -v "$c" >/dev/null 2>&1 && { FC="$c"; break; }; done
[[ -n "$FC" ]] || fail "no gfortran found"
command -v python3 >/dev/null 2>&1 || fail "no python3"

STUB="$SCRATCH/stubs"; mkdir -p "$STUB" "$SCRATCH/obj"

cat > "$STUB/stub_f90_assert.F90" <<'EOF'
subroutine f90_assert(file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'Assertion failed at ', file, ':', line
  error stop 9
end subroutine
EOF

cat > "$STUB/stub_parallel_communication.F90" <<'EOF'
module parallel_communication
  use,intrinsic :: iso_fortran_env, only: r8 => real64, r4 => real32
  implicit none
  logical, parameter :: is_IOP = .true.
  integer, parameter :: nPE = 1, this_PE = 1, IO_PE = 1
  interface broadcast
    module procedure b_i, b_l, b_r, b_s, b_c, b_i1, b_l1, b_r1, b_c1
  end interface
  interface global_any
    module procedure ga0, ga1
  end interface
contains
  subroutine b_i(x);  integer :: x; end subroutine
  subroutine b_l(x);  logical :: x; end subroutine
  subroutine b_r(x);  real(r8) :: x; end subroutine
  subroutine b_s(x);  real(r4) :: x; end subroutine
  subroutine b_c(x);  character(*) :: x; end subroutine
  subroutine b_i1(x); integer :: x(:); end subroutine
  subroutine b_l1(x); logical :: x(:); end subroutine
  subroutine b_r1(x); real(r8) :: x(:); end subroutine
  subroutine b_c1(x); character(*) :: x(:); end subroutine
  logical function ga0(x); logical, intent(in) :: x; ga0 = x; end function
  logical function ga1(x); logical, intent(in) :: x(:); ga1 = any(x); end function
end module
EOF

cat > "$STUB/stub_truchas_logging_services.F90" <<'EOF'
module truchas_logging_services
  implicit none
  integer, parameter :: TLS_VERB_SILENT=0, TLS_VERB_NORMAL=1, TLS_VERB_NOISY=2
  interface TLS_info
    module procedure info0, info1, info_adv
  end interface
  interface TLS_warn
    module procedure warn0, warn1
  end interface
  interface TLS_error
    module procedure err0, err1
  end interface
contains
  subroutine info0(message, verbosity)
    character(*), intent(in) :: message
    integer, intent(in), optional :: verbosity
    write(*,'(a)') trim(message)
  end subroutine
  subroutine info1(message, verbosity)
    character(*), intent(in) :: message(:)
    integer, intent(in), optional :: verbosity
    write(*,'(a)') message
  end subroutine
  subroutine info_adv(message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    integer, intent(in), optional :: verbosity
    write(*,'(a)') trim(message)
  end subroutine
  subroutine warn0(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'WARNING: ' // trim(message)
  end subroutine
  subroutine warn1(message)
    character(*), intent(in) :: message(:)
    write(*,'(a)') message
  end subroutine
  subroutine err0(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'ERROR: ' // trim(message)
  end subroutine
  subroutine err1(message)
    character(*), intent(in) :: message(:)
    write(*,'(a)') message
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'FATAL: ' // trim(message)
    error stop 3
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'PANIC: ' // trim(message)
    error stop 3
  end subroutine
  subroutine TLS_exit()
    stop
  end subroutine
end module
EOF

cat > "$STUB/stub_truchas_env.F90" <<'EOF'
module truchas_env
  implicit none
  character(1024) :: input_dir = './', output_dir = './', output_file_name = 'out', prefix = 'out', input_file = 'in'
end module
EOF

cat > "$SCRATCH/resolve.py" <<'EOF'
import os, re, sys
src, stubdir, tpl = sys.argv[1], sys.argv[2], sys.argv[3]
mains = sys.argv[4:]
use_re = re.compile(r'^\s*use\b(?:\s*,\s*(intrinsic|non_intrinsic))?\s*(?:::)?\s*([a-z_][a-z0-9_]*)', re.I)
mod_re = re.compile(r'^\s*module\s+([a-z_][a-z0-9_]*)\s*(?:!.*)?$', re.I)
def scan(path):
    uses, mods = set(), set()
    with open(path, errors='replace') as f:
        for line in f:
            l = line.split('!')[0]
            m = use_re.match(l)
            if m:
                if (m.group(1) or '').lower() != 'intrinsic':
                    uses.add(m.group(2).lower())
                continue
            m = mod_re.match(l)
            if m and m.group(1).lower() != 'procedure':
                mods.add(m.group(1).lower())
    return uses, mods
stubs = {}
for fn in sorted(os.listdir(stubdir)):
    if fn.endswith('.F90'):
        p = os.path.join(stubdir, fn)
        for m in scan(p)[1]:
            stubs[m] = p
defs = {}
for root, dirs, files in sorted(os.walk(src)):
    dirs[:] = sorted(d for d in dirs if d.lower() not in ('test', 'tests', '.git'))
    for fn in sorted(files):
        if fn.endswith(('.F90', '.f90')):
            p = os.path.join(root, fn)
            for m in scan(p)[1]:
                defs.setdefault(m, p)
libdir = os.path.join(tpl, 'lib')
external = set(x[:-4] for x in os.listdir(libdir) if x.endswith('.mod'))
external |= {'iso_fortran_env', 'iso_c_binding', 'ieee_arithmetic', 'ieee_exceptions', 'ieee_features', 'mpi', 'mpi_f08'}
order, state = [], {}
def visit(path):
    if path in state: return
    state[path] = 1
    uses, mods = scan(path)
    for u in sorted(uses):
        if u in mods: continue
        if u in stubs: visit(stubs[u])
        elif u in external: continue
        elif u in defs: visit(defs[u])
        else:
            sys.stderr.write('unresolved module %s (used in %s)\n' % (u, path)); sys.exit(1)
    order.append(path)
visit(os.path.join(stubdir, 'stub_f90_assert.F90'))
for m in mains: visit(m)
print('\n'.join(order))
EOF

# ---------------- hidden behavioural test of DED_HEAD ----------------
cat > "$SCRATCH/hidden_ded_head_test.F90" <<'EOF'
program hidden_ded_head_test
  use,intrinsic :: iso_fortran_env, only: r8 => real64, output_unit
  use parameter_list_type
  use toolpath_type
  use toolpath_factory
  use toolpath_table
  use ded_head_type
  implicit none
  real(r8), parameter :: PI = 3.141592653589793_r8
  real(r8), parameter :: TOL = 1.0e-12_r8
  integer :: nfail = 0

  call mk('tp1', '[["setflag",0],["dwell",2],["clrflag",0],["dwell",2],["setflag",0],["dwell",2]]')
  call mk('tp2', '[["setflag",0],["dwell",1],["setflag",1],["dwell",1],["clrflag",0],["dwell",1],["setflag",0],["dwell",1]]')
  call mk('tp3', '[["dwell",1],["setflag",0],["dwell",2],["clrflag",0],["dwell",2]]')
  call mk('tp4', '[["dwell",1],["setflag",1],["dwell",1]]')

  call case_ref_fade
  call case_no_fade
  call case_ref_init
  call case_tp2
  call case_tp2_init
  call case_tp3
  call case_tp4
  call case_noop_advance

  if (nfail == 0) then
    write(output_unit,'(a)') 'ALL-OKAY'
  else
    write(output_unit,'(a,i0)') 'NFAIL=', nfail
    error stop 1
  end if

contains

  subroutine mk(name, cmd)
    character(*), intent(in) :: name, cmd
    type(parameter_list) :: params
    type(toolpath), allocatable :: tp
    integer :: stat
    character(:), allocatable :: errmsg
    call params%set('command-string', cmd)
    call alloc_toolpath(tp, params, stat, errmsg)
    if (stat /= 0) then
      write(output_unit,'(a)') 'toolpath error: ' // errmsg
      error stop 2
    end if
    call insert_toolpath(name, tp)
  end subroutine

  subroutine set_params(params, tpname, tau, absorp)
    type(parameter_list), intent(inout) :: params
    character(*), intent(in) :: tpname
    real(r8), intent(in) :: tau, absorp
    type(parameter_list), pointer :: lp
    call params%set('toolpath', tpname)
    call params%set('laser-absorp', absorp)
    call params%set('laser-time-constant', tau)
    lp => params%sublist('laser')
    call lp%set('type', 'gaussian')
    call lp%set('power', 0.5_r8*PI)
    call lp%set('sigma', 1.0_r8)
  end subroutine

  subroutine chk(label, got, ref)
    character(*), intent(in) :: label
    real(r8), intent(in) :: got, ref
    if (.not.(abs(got-ref) <= TOL)) then
      nfail = nfail + 1
      write(output_unit,'(a,2es24.15)') 'MISMATCH ' // label // ': got/ref=', got, ref
    end if
  end subroutine

  subroutine case_ref_fade
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, ref(0:6), tau, t
    integer :: n
    tau = 0.5_r8
    call set_params(params, 'tp1', tau, 1.0_r8)
    do n = 0, 2
      ref(n) = 1 - exp(-n/tau)
    end do
    do n = 3, 4
      ref(n) = ref(2)*exp((2-n)/tau)
    end do
    do n = 5, 6
      ref(n) = 1 - (1-ref(4))*exp((4-n)/tau)
    end do
    call head%init(params, 0.0_r8)
    do n = 0, 2
      t = n; call chk('ref_fade', head%laser_irrad(t, r), ref(n))
    end do
    call head%next_tp_segment(2.0_r8)
    do n = 2, 4
      t = n; call chk('ref_fade', head%laser_irrad(t, r), ref(n))
    end do
    call head%next_tp_segment(4.0_r8)
    do n = 4, 6
      t = n; call chk('ref_fade', head%laser_irrad(t, r), ref(n))
    end do
  end subroutine

  subroutine case_no_fade
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, t, r2(3)
    integer :: n
    call set_params(params, 'tp1', 0.0_r8, 0.8_r8)
    r2 = [0.3_r8, -0.2_r8, 5.0_r8]
    call head%init(params, 0.0_r8)
    do n = 0, 2
      t = n; call chk('no_fade_on', head%laser_irrad(t, r), 0.8_r8)
    end do
    call chk('no_fade_on_offc', head%laser_irrad(1.5_r8, r2), 0.8_r8*exp(-2*(0.09_r8+0.04_r8)))
    call head%next_tp_segment(2.0_r8)
    do n = 2, 4
      t = n; call chk('no_fade_off', head%laser_irrad(t, r), 0.0_r8)
    end do
    call head%next_tp_segment(4.0_r8)
    do n = 4, 6
      t = n; call chk('no_fade_on2', head%laser_irrad(t, r), 0.8_r8)
    end do
    call head%init(params, 3.0_r8)
    call chk('no_fade_init_off', head%laser_irrad(3.0_r8, r), 0.0_r8)
    call head%init(params, 5.0_r8)
    call chk('no_fade_init_on', head%laser_irrad(5.0_r8, r), 0.8_r8)
  end subroutine

  subroutine case_ref_init
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, tau
    tau = 0.5_r8
    call set_params(params, 'tp1', tau, 1.0_r8)
    call head%init(params, 1.0_r8)
    call chk('init1', head%laser_irrad(1.0_r8, r), 1 - exp(-1.0_r8/tau))
    call head%init(params, 3.0_r8)
    call chk('init3', head%laser_irrad(3.0_r8, r), exp((2-3.0_r8)/tau))
    call head%init(params, 5.5_r8)
    call chk('init5.5', head%laser_irrad(5.5_r8, r), 1 - exp((4-5.5_r8)/tau))
    call head%init(params, 2.0_r8)
    call chk('init2', head%laser_irrad(2.0_r8, r), 1.0_r8)
    call chk('init2b', head%laser_irrad(2.7_r8, r), exp(-0.7_r8/tau))
  end subroutine

  subroutine case_tp2
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3), tau, a, a2, a3, absorp, g
    tau = 0.7_r8; absorp = 0.6_r8
    r = [0.25_r8, 0.1_r8, 0.0_r8]
    g = exp(-2*(0.0625_r8+0.01_r8))
    call set_params(params, 'tp2', tau, absorp)
    call head%init(params, 0.0_r8)
    a = 1 - exp(-0.5_r8/tau)
    call chk('tp2_0.5', head%laser_irrad(0.5_r8, r), absorp*a*g)
    call head%next_tp_segment(1.0_r8)
    a = 1 - exp(-1.5_r8/tau)
    call chk('tp2_1.5', head%laser_irrad(1.5_r8, r), absorp*a*g)
    call head%next_tp_segment(2.0_r8)
    a2 = 1 - exp(-2.0_r8/tau)
    a = a2*exp(-0.4_r8/tau)
    call chk('tp2_2.4', head%laser_irrad(2.4_r8, r), absorp*a*g)
    call head%next_tp_segment(3.0_r8)
    a3 = a2*exp(-1.0_r8/tau)
    a = 1 - (1-a3)*exp(-0.6_r8/tau)
    call chk('tp2_3.6', head%laser_irrad(3.6_r8, r), absorp*a*g)
    call head%next_tp_segment(4.0_r8)
    a = 1 - (1-a3)*exp(-2.5_r8/tau)
    call chk('tp2_5.5', head%laser_irrad(5.5_r8, r), absorp*a*g)
  end subroutine

  subroutine case_tp2_init
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, tau
    tau = 0.7_r8
    call set_params(params, 'tp2', tau, 1.0_r8)
    call head%init(params, 1.5_r8)
    call chk('tp2i_1.5', head%laser_irrad(1.5_r8, r), 1 - exp(-1.5_r8/tau))
    call head%init(params, 2.5_r8)
    call chk('tp2i_2.5', head%laser_irrad(2.5_r8, r), exp(-0.5_r8/tau))
    call head%init(params, 3.25_r8)
    call chk('tp2i_3.25', head%laser_irrad(3.25_r8, r), 1 - exp(-0.25_r8/tau))
    call head%next_tp_segment(4.0_r8)
    call chk('tp2i_6', head%laser_irrad(6.0_r8, r), 1 - exp(-3.0_r8/tau))
  end subroutine

  subroutine case_tp3
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, tau, a3
    tau = 0.4_r8
    call set_params(params, 'tp3', tau, 1.0_r8)
    call head%init(params, -2.0_r8)
    call chk('tp3_-2', head%laser_irrad(-2.0_r8, r), 0.0_r8)
    call head%next_tp_segment(0.0_r8)
    call chk('tp3_0.5', head%laser_irrad(0.5_r8, r), 0.0_r8)
    call head%next_tp_segment(1.0_r8)
    call chk('tp3_1', head%laser_irrad(1.0_r8, r), 0.0_r8)
    call chk('tp3_2', head%laser_irrad(2.0_r8, r), 1 - exp(-1.0_r8/tau))
    call head%next_tp_segment(3.0_r8)
    a3 = 1 - exp(-2.0_r8/tau)
    call chk('tp3_3', head%laser_irrad(3.0_r8, r), a3)
    call chk('tp3_4', head%laser_irrad(4.0_r8, r), a3*exp(-1.0_r8/tau))
    call head%next_tp_segment(5.0_r8)
    call chk('tp3_7', head%laser_irrad(7.0_r8, r), a3*exp(-4.0_r8/tau))
    call head%init(params, 0.5_r8)
    call chk('tp3i_0.5', head%laser_irrad(0.5_r8, r), 0.0_r8)
    call head%init(params, 10.0_r8)
    call chk('tp3i_10', head%laser_irrad(10.0_r8, r), exp(-7.0_r8/tau))
  end subroutine

  subroutine case_tp4
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8
    call set_params(params, 'tp4', 0.5_r8, 1.0_r8)
    call head%init(params, 0.5_r8)
    call chk('tp4_0.5', head%laser_irrad(0.5_r8, r), 0.0_r8)
    call head%next_tp_segment(1.0_r8)
    call chk('tp4_1.5', head%laser_irrad(1.5_r8, r), 0.0_r8)
    call head%next_tp_segment(2.0_r8)
    call chk('tp4_3', head%laser_irrad(3.0_r8, r), 0.0_r8)
  end subroutine

  subroutine case_noop_advance
    type(parameter_list) :: params
    type(ded_head) :: head
    real(r8) :: r(3) = 0.0_r8, tau
    tau = 0.5_r8
    call set_params(params, 'tp1', tau, 1.0_r8)
    call head%init(params, 0.0_r8)
    call head%next_tp_segment(1.0_r8)
    call chk('noop_1.5', head%laser_irrad(1.5_r8, r), 1 - exp(-1.5_r8/tau))
    call head%next_tp_segment(2.0_r8)
    call chk('noop_3', head%laser_irrad(3.0_r8, r), (1 - exp(-2.0_r8/tau))*exp(-1.0_r8/tau))
  end subroutine

end program
EOF

# ---------------- hidden namelist test ----------------
cat > "$SCRATCH/hidden_nml_test.F90" <<'EOF'
program hidden_nml_test
  use,intrinsic :: iso_fortran_env, only: r8 => real64, output_unit
  use parameter_list_type
  use toolpath_type
  use toolpath_factory
  use toolpath_table
  use ded_head_namelist
  implicit none
  type(parameter_list) :: params
  type(toolpath), allocatable :: tp
  integer :: stat, lun
  character(:), allocatable :: errmsg
  character(1024) :: fname
  real(r8) :: tau
  call params%set('command-string', '[["setflag",0],["dwell",2]]')
  call alloc_toolpath(tp, params, stat, errmsg)
  if (stat /= 0) error stop 2
  call insert_toolpath('tp1', tp)
  call get_command_argument(1, fname)
  open(newunit=lun, file=trim(fname), action='read', status='old')
  call read_ded_head_namelist(lun)
  if (.not.associated(ded_params)) then
    write(output_unit,'(a)') 'NO-PARAMS'
    error stop 4
  end if
  call ded_params%get('laser-time-constant', tau)
  write(output_unit,'(a,es24.15)') 'TAU=', tau
  if (abs(tau - 0.375_r8) > 1.0e-14_r8) error stop 5
  write(output_unit,'(a)') 'NML-OKAY'
end program
EOF

cat > "$SCRATCH/ded.inp" <<'EOF'
&DED_HEAD
  toolpath = 'tp1'
  laser_absorp = 0.4
  laser_time_const = 0.375
  laser_power = 100.0
  laser_type = 'gaussian'
  laser_sigma = 0.5
/
EOF

build_prog() {  # $1 = main source, $2 = output exe, $3 = object subdir
  local main="$1" exe="$2" od="$SCRATCH/obj/$3"
  mkdir -p "$od"
  local list
  list="$(python3 "$SCRATCH/resolve.py" "$TSRC" "$STUB" "$TPL" "$main")" || return 1
  local objs=() i=0 f
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    i=$((i+1))
    local o="$od/$(printf '%03d' $i)_$(basename "${f%.*}").o"
    if ! (cd "$od" && "$FC" -c -cpp -ffree-line-length-none -O0 \
        -I"$TSRC/utilities" -I"$(dirname "$f")" -I"$TPL/lib" -J"$od" \
        "$f" -o "$o") >"$od/compile.log" 2>&1; then
      echo "compile failed: $f"; tail -n 30 "$od/compile.log"; return 1
    fi
    objs+=("$o")
  done <<< "$list"
  "$FC" "${objs[@]}" -L"$TPL/lib" -lpetaca -lyajl -Wl,-rpath,"$TPL/lib" -o "$exe" \
      >"$od/link.log" 2>&1 || { echo "link failed"; tail -n 30 "$od/link.log"; return 1; }
}

echo "== building DED_HEAD behaviour test"
build_prog "$SCRATCH/hidden_ded_head_test.F90" "$SCRATCH/t_ded" ded || fail "build of DED_HEAD test failed"
echo "== running DED_HEAD behaviour test"
out="$(cd "$SCRATCH" && timeout 120 ./t_ded 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && grep -qx 'ALL-OKAY' <<< "$out" || fail "DED_HEAD behaviour test failed (rc=$rc)"

echo "== building DED_HEAD namelist test"
build_prog "$SCRATCH/hidden_nml_test.F90" "$SCRATCH/t_nml" nml || fail "build of namelist test failed"
out="$(cd "$SCRATCH" && timeout 60 ./t_nml "$SCRATCH/ded.inp" 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && grep -qx 'NML-OKAY' <<< "$out" || fail "DED_HEAD namelist test failed (rc=$rc)"

echo PASS
exit 0
