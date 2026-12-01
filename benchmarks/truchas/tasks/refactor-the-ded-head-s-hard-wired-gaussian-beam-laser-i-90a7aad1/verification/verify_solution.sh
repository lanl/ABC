#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
T="$SRC"
[[ -d $T/src/truchas ]] || T="$SRC/truchas"
[[ -d $T/src/truchas ]] || fail "cannot locate Truchas source tree under $SRC"
S="$T/src/truchas"
CMK="$S/physics/TruchasFiles.cmake"
[[ -f $CMK ]] || fail "missing $CMK"

cd "$SCRATCH"
mkdir -p obj stubs

cat > stubs/parallel_communication.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  public :: is_IOP, broadcast, nPE, this_PE, IO_PE, global_any, global_all
  integer, save :: nPE = 1, this_PE = 1, IO_PE = 1
  logical, save :: is_IOP = .true.
  interface broadcast
    module procedure bcast_any
  end interface
contains
  subroutine bcast_any(x)
    type(*), intent(inout) :: x(..)
  end subroutine
  logical function global_any(a)
    logical, intent(in) :: a
    global_any = a
  end function
  logical function global_all(a)
    logical, intent(in) :: a
    global_all = a
  end function
end module
EOF

cat > stubs/truchas_logging_services.F90 <<'EOF'
module truchas_logging_services
  use,intrinsic :: iso_fortran_env, only: error_unit
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_exit, TLS_panic, TLS_debug
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP
  type, public :: verb_level
    integer :: level = 1
  end type
  type(verb_level), parameter, public :: TLS_VERB_SILENT = verb_level(0)
  type(verb_level), parameter, public :: TLS_VERB_NORMAL = verb_level(1)
  type(verb_level), parameter, public :: TLS_VERB_NOISY  = verb_level(2)
  type(verb_level), save, public :: TLS_verbosity = verb_level(1)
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
  subroutine info_s(message, verbosity)
    character(*), intent(in) :: message
    type(verb_level), intent(in), optional :: verbosity
    write(error_unit,'(a)') trim(message)
  end subroutine
  subroutine info_a(message, verbosity)
    character(*), intent(in) :: message(:)
    type(verb_level), intent(in), optional :: verbosity
    write(error_unit,'(a)') message
  end subroutine
  subroutine info_adv(message, advance, verbosity)
    character(*), intent(in) :: message
    logical, intent(in) :: advance
    type(verb_level), intent(in), optional :: verbosity
    write(error_unit,'(a)') message
  end subroutine
  subroutine warn_s(message)
    character(*), intent(in) :: message
    write(error_unit,'(a)') 'WARNING: '//trim(message)
  end subroutine
  subroutine warn_a(message)
    character(*), intent(in) :: message(:)
    write(error_unit,'(a)') message
  end subroutine
  subroutine err_s(message)
    character(*), intent(in) :: message
    write(error_unit,'(a)') 'ERROR: '//trim(message)
  end subroutine
  subroutine err_a(message)
    character(*), intent(in) :: message(:)
    write(error_unit,'(a)') message
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(error_unit,'(a)') 'FATAL: '//trim(message)
    error stop 17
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
  subroutine TLS_exit
    error stop 18
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    write(error_unit,'(a)') 'PANIC: '//trim(message)
    error stop 19
  end subroutine
  subroutine TLS_debug(message)
    character(*), intent(in) :: message
  end subroutine
end module
EOF

SUPPORT=(
  "$S/utilities/kinds.F90"
  "$S/utilities/string_utilities.F90"
  "$S/utilities/input_utilities.F90"
  "$S/utilities/truchas_env.F90"
  "$S/utilities/f90_assert.F90"
  "$S/utilities/sort_module.F90"
  "$S/setup/scalars/constants_module.F90"
  "$S/functions/scalar_func_class.F90"
  "$S/toolpath/xyz_motion_class.F90"
  "$S/toolpath/dwell_xyz_motion_type.F90"
  "$S/toolpath/linear_xyz_motion_type.F90"
  "$S/toolpath/toolpath_type.F90"
  "$S/toolpath/toolpath_table.F90"
  "$S/drivers/simulation_event_queue.F90"
  "$SCRATCH/stubs/parallel_communication.F90"
  "$SCRATCH/stubs/truchas_logging_services.F90"
)
for f in "${SUPPORT[@]}"; do [[ -f $f ]] || fail "missing support source $f"; done

mapfile -t AM < <(grep -o 'physics/additive_manufacturing/[A-Za-z0-9_/]*\.[Ff]90' "$CMK" | sort -u)
(( ${#AM[@]} > 0 )) || fail "no additive_manufacturing sources registered in TruchasFiles.cmake"
AMF=()
for f in "${AM[@]}"; do
  [[ -f $S/$f ]] || fail "registered source $f does not exist"
  AMF+=("$S/$f")
done

mapfile -t EXTRA < <(python3 - "$S" "${SUPPORT[@]}" "${AMF[@]}" <<'PY'
import os, re, sys
S = sys.argv[1]; given = sys.argv[2:]
modre = re.compile(r'^\s*module\s+(\w+)\s*$', re.I | re.M)
usere = re.compile(r'^\s*use\s*(?:,\s*(intrinsic|non_intrinsic)\s*)?(?:::)?\s*(\w+)', re.I | re.M)
defs = {}
for root, dirs, files in os.walk(S):
    dirs[:] = [d for d in dirs if d.lower() not in ('test', 'tests')]
    for f in files:
        if f.endswith(('.F90', '.f90')):
            path = os.path.join(root, f)
            try: txt = open(path, errors='replace').read()
            except OSError: continue
            for m in modre.findall(txt):
                defs.setdefault(m.lower(), path)
have = set()
for f in given:
    have.update(m.lower() for m in modre.findall(open(f, errors='replace').read()))
queue = list(given); added = []
while queue:
    f = queue.pop()
    for kind, m in usere.findall(open(f, errors='replace').read()):
        m = m.lower()
        if kind.lower() == 'intrinsic' or m in have: continue
        if m in defs:
            have.add(m); added.append(defs[m]); queue.append(defs[m])
for a in dict.fromkeys(added): print(a)
PY
)
pending_extra=("${EXTRA[@]+"${EXTRA[@]}"}")

FFLAGS=(-cpp -ffree-line-length-none -fimplicit-none -O0 -fPIC -I"$S/utilities" -I"$TPL/lib" -J obj -Iobj)
pending=("${SUPPORT[@]}" "${pending_extra[@]+"${pending_extra[@]}"}" "${AMF[@]}")
OBJS=()
while (( ${#pending[@]} > 0 )); do
  next=(); progress=0
  for f in "${pending[@]}"; do
    o="obj/$(basename "${f%.*}")_$(echo "$f" | md5sum | cut -c1-6).o"
    if $FC "${FFLAGS[@]}" -c "$f" -o "$o" >"$SCRATCH/last_compile.log" 2>&1; then
      OBJS+=("$o"); progress=1
    else
      next+=("$f")
    fi
  done
  if (( ! progress )); then
    for f in "${next[@]}"; do echo "--- compile failure: $f"; $FC "${FFLAGS[@]}" -c "$f" -o /dev/null 2>&1 | head -20; done
    fail "could not compile sources"
  fi
  pending=("${next[@]+"${next[@]}"}")
done

cat > driver.F90 <<'EOF'
program ded_driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use toolpath_type
  use toolpath_table, only: insert_toolpath
  use ded_head_driver, only: read_ded_head_namelist, ded_head_init, alloc_ded_head_laser_func
  use scalar_func_class
  implicit none
  type(toolpath), allocatable :: tp
  class(scalar_func), allocatable :: f
  real(r8) :: r0(3), x(3), fx
  character(512) :: deck
  integer :: lun, i, j, k
  real(r8), parameter :: offs(5) = [0.0_r8, 0.7_r8, -1.3_r8, 2.1_r8, 3.4_r8]
  real(r8), parameter :: zoffs(4) = [0.0_r8, 1.5_r8, -4.0_r8, 9.0_r8]

  call get_command_argument(1, deck)
  r0 = [1.0_r8, 2.0_r8, 3.0_r8]
  allocate(tp)
  call tp%append_path_segment(new_start_segment(10.0_r8, r0, 1))
  call tp%append_path_segment(new_final_segment(10.0_r8, r0, 1))
  call insert_toolpath('tp1', tp)

  open(newunit=lun, file=trim(deck), action='read', status='old')
  call read_ded_head_namelist(lun)
  close(lun)
  call ded_head_init(0.0_r8)
  call alloc_ded_head_laser_func(f)
  write(*,'(a)') 'ACCEPTED'
  do i = 1, size(offs)
    do j = 1, size(offs)
      do k = 1, size(zoffs)
        x = r0 + [offs(i), offs(j), zoffs(k)]
        fx = f%eval([0.5_r8, x(1), x(2), x(3)])
        write(*,'(a,4(1x,es24.16e3))') 'VAL', offs(i), offs(j), zoffs(k), fx
      end do
    end do
  end do
end program
EOF
$FC "${FFLAGS[@]}" -c driver.F90 -o obj/driver.o > drv.log 2>&1 || { cat drv.log | head -30; fail "test driver failed to compile against the DED head interfaces"; }
$FC -o ded_test obj/driver.o "${OBJS[@]}" -L"$TPL/lib" -Wl,-rpath,"$TPL/lib" -lpetaca -lyajl > link.log 2>&1 || { head -30 link.log; fail "link failed"; }

run_deck() { # name, body
  printf '&DED_HEAD\n  toolpath = %s\n%s\n/\n' "'tp1'" "$2" > "deck_$1.inp"
  timeout 60 ./ded_test "deck_$1.inp" > "out_$1.txt" 2> "err_$1.txt"
  echo $? > "rc_$1.txt"
}

run_deck gauss "  laser_type = 'gaussian'
  laser_absorp = 0.4
  laser_power = 100.0
  laser_sigma = 2.0"
run_deck gauss2 "  laser_type = 'gaussian'
  laser_absorp = 0.9
  laser_power = 35.0
  laser_sigma = 0.8"
run_deck beam "  laser_type = 'gaussian beam'
  laser_absorp = 0.5
  laser_power = 50.0
  laser_wave_length = 1.0
  laser_waist_radius = 1.2
  laser_beam_param = 1.5"
run_deck bad_type "  laser_type = 'tophat'
  laser_absorp = 0.4
  laser_power = 100.0
  laser_sigma = 2.0"
run_deck no_type "  laser_absorp = 0.5
  laser_power = 50.0
  laser_wave_length = 1.0
  laser_waist_radius = 1.2
  laser_beam_param = 1.5"
run_deck no_sigma "  laser_type = 'gaussian'
  laser_absorp = 0.4
  laser_power = 100.0"
run_deck beam_no_waist "  laser_type = 'gaussian beam'
  laser_absorp = 0.5
  laser_power = 50.0
  laser_wave_length = 1.0
  laser_beam_param = 1.5"

python3 - <<'PY' || fail "behavioural checks failed"
import math, sys
ok = True
def load(name):
    rc = int(open(f"rc_{name}.txt").read().strip())
    lines = open(f"out_{name}.txt").read().splitlines()
    acc = any(l.strip() == "ACCEPTED" for l in lines)
    vals = []
    for l in lines:
        p = l.split()
        if p and p[0] == "VAL":
            vals.append(tuple(float(v) for v in p[1:5]))
    return rc, acc, vals

def gauss(P, s, dx, dy, dz):
    return 2*P/(math.pi*s*s)*math.exp(-2*(dx*dx+dy*dy)/(s*s))

def beam(P, lam, w0, msq, dx, dy, dz):
    c1 = 0.5*w0*w0
    c2 = math.pi*w0*w0/(lam*msq)
    c4 = c1*(1+(dz/c2)**2)
    return P/math.pi*math.exp(-(dx*dx+dy*dy)/c4)/c4

cases = {
  "gauss":  (0.4, lambda dx,dy,dz: gauss(100.0, 2.0, dx,dy,dz)),
  "gauss2": (0.9, lambda dx,dy,dz: gauss(35.0, 0.8, dx,dy,dz)),
  "beam":   (0.5, lambda dx,dy,dz: beam(50.0, 1.0, 1.2, 1.5, dx,dy,dz)),
}
for name, (a, fn) in cases.items():
    rc, acc, vals = load(name)
    if rc != 0 or not acc or len(vals) != 100:
        print(f"case {name}: run failed (rc={rc}, accepted={acc}, nvals={len(vals)})")
        print(open(f"err_{name}.txt").read()[-2000:])
        ok = False
        continue
    nbad = 0
    for dx, dy, dz, fx in vals:
        exp = -a*fn(dx, dy, dz)
        tol = 1e-6*abs(exp) + 1e-12*abs(-a*fn(0,0,0))
        if not math.isfinite(fx) or abs(fx-exp) > tol:
            if nbad < 5:
                print(f"case {name}: offset ({dx},{dy},{dz}) got {fx!r}, expected {exp!r}")
            nbad += 1
    if nbad:
        print(f"case {name}: {nbad} mismatches")
        ok = False
    else:
        print(f"case {name}: ok")

for name in ["bad_type", "no_type", "no_sigma", "beam_no_waist"]:
    rc, acc, vals = load(name)
    if rc == 0 or vals:
        print(f"case {name}: invalid input was not rejected (rc={rc})")
        ok = False
    else:
        print(f"case {name}: rejected ok")
sys.exit(0 if ok else 1)
PY

echo PASS
