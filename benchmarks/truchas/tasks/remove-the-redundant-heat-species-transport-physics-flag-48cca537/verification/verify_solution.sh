#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=""
for c in gfortran-11 gfortran; do command -v "$c" >/dev/null 2>&1 && { FC="$c"; break; }; done
[[ -n $FC ]] || fail "no gfortran"

T="$SRC/src/truchas"
for f in drivers/physics_module.F90 input/physics_input_module.F90 utilities/kinds.F90 \
         utilities/string_utilities.F90 utilities/input_utilities.F90; do
  [[ -f $T/$f ]] || fail "missing $f"
done

############ 1. Static check: removed flag no longer referenced in Fortran code
python3 - "$T" <<'PY' || fail "heat_species_transport still referenced in Fortran source"
import os, re, sys
root = sys.argv[1]
pat = re.compile(r'(?<![A-Za-z0-9_/])heat_species_transport(?![A-Za-z0-9_/])', re.I)
bad = []
for d, _, fs in os.walk(root):
    for f in fs:
        if not f.lower().endswith(('.f90', '.fpp', '.f', '.inc')):
            continue
        p = os.path.join(d, f)
        try:
            lines = open(p, errors='replace').read().splitlines()
        except Exception:
            continue
        for i, line in enumerate(lines, 1):
            code = line.split('!', 1)[0]
            if pat.search(code):
                bad.append(f"{p}:{i}: {line.strip()}")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY

############ 2. Behavioural harness around the real PHYSICS namelist reader
H="$SCRATCH/h"; mkdir -p "$H"
cat > "$H/stubs.F90" <<'F'
module parallel_communication
  implicit none
  logical, parameter :: is_IOP = .true.
  integer, parameter :: nPE = 1, this_PE = 1, io_pe = 1
  interface broadcast
    module procedure bl, bi, br, bc, bla, bia, bra
  end interface
  interface global_any
    module procedure ga
  end interface
contains
  subroutine bl(x); logical, intent(inout) :: x; end subroutine
  subroutine bi(x); integer, intent(inout) :: x; end subroutine
  subroutine br(x); real(kind(1.0d0)), intent(inout) :: x; end subroutine
  subroutine bc(x); character(*), intent(inout) :: x; end subroutine
  subroutine bla(x); logical, intent(inout) :: x(:); end subroutine
  subroutine bia(x); integer, intent(inout) :: x(:); end subroutine
  subroutine bra(x); real(kind(1.0d0)), intent(inout) :: x(:); end subroutine
  logical function ga(x); logical, intent(in) :: x; ga = x; end function
end module

module pgslib_module
  implicit none
  interface PGSLib_BCAST
    module procedure bl, bi, br, bc, bla, bia, bra
  end interface
  interface PGSLib_GLOBAL_ANY
    module procedure ga
  end interface
contains
  subroutine bl(x); logical, intent(inout) :: x; end subroutine
  subroutine bi(x); integer, intent(inout) :: x; end subroutine
  subroutine br(x); real(kind(1.0d0)), intent(inout) :: x; end subroutine
  subroutine bc(x); character(*), intent(inout) :: x; end subroutine
  subroutine bla(x); logical, intent(inout) :: x(:); end subroutine
  subroutine bia(x); integer, intent(inout) :: x(:); end subroutine
  subroutine bra(x); real(kind(1.0d0)), intent(inout) :: x(:); end subroutine
  logical function ga(x); logical, intent(in) :: x; ga = x; end function
end module

module truchas_logging_services
  implicit none
  interface TLS_info
    module procedure i_s, i_a
  end interface
  interface TLS_warn
    module procedure w_s, w_a
  end interface
  interface TLS_error
    module procedure e_s, e_a
  end interface
  interface TLS_fatal
    module procedure f_s
  end interface
contains
  subroutine i_s(m); character(*), intent(in) :: m; end subroutine
  subroutine i_a(m); character(*), intent(in) :: m(:); end subroutine
  subroutine w_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'HARNESS-WARN: ', m; end subroutine
  subroutine w_a(m); character(*), intent(in) :: m(:); end subroutine
  subroutine e_s(m); character(*), intent(in) :: m; write(*,'(2a)') 'HARNESS-ERROR: ', m; end subroutine
  subroutine e_a(m); character(*), intent(in) :: m(:); write(*,'(a)') 'HARNESS-ERROR'; end subroutine
  subroutine f_s(m); character(*), intent(in) :: m
    write(*,'(2a)') 'HARNESS-FATAL: ', m; stop 7
  end subroutine
  subroutine TLS_fatal_if_any(errc, m)
    logical, intent(in) :: errc; character(*), intent(in) :: m
    if (errc) then; write(*,'(2a)') 'HARNESS-FATAL: ', m; stop 7; end if
  end subroutine
end module

module parallel_info_module
  implicit none
  type :: pinfo
    logical :: UseGlobalServices = .true.
    logical :: IOP = .true.
    integer :: nPE = 1, thisPE = 1, IOP_PE = 1
  end type
  type(pinfo), save :: p_info
end module

module fluid_data_module
  use kinds, only: r8
  implicit none
  logical, save :: fluid_flow, applyflow = .false., boussinesq_approximation
  real(r8), save :: void_pressure, qin, qout
end module

module porous_drag_data
  implicit none
  logical, save :: porous_flow
end module

module surface_tension_module
  implicit none
  logical, save :: surface_tension = .false.
end module

module viscous_data_module
  implicit none
  logical, save :: inviscid, stokes
end module

module body_data_module
  use kinds, only: r8
  implicit none
  real(r8), save :: Body_Force(3)
end module

module solid_mechanics_input
  implicit none
  logical, save :: solid_mechanics, solid_mechanics_body_force
end module

module EM_data_proxy
  implicit none
  logical, save :: em_on = .false.
contains
  subroutine SET_EM_SIMULATION_ON_OR_OFF(on)
    logical, intent(in) :: on
    em_on = on
  end subroutine
  logical function EM_is_on(); EM_is_on = em_on; end function
end module

module diffusion_solver_data
  implicit none
  logical, public :: ds_enabled = .false.
  character(32), public :: system_type = ''
  integer,  public :: num_species = 0
end module
F
cat > "$H/driver.F90" <<'F'
program driver
  use physics_input_module, only: PHYSICS_INPUT
  use physics_module, only: heat_transport, species_transport, number_of_species
  use diffusion_solver_data, only: ds_enabled, system_type, num_species
  implicit none
  character(1024) :: fname
  integer :: lun
  call get_command_argument(1, fname)
  open(newunit=lun, file=trim(fname), status='old', action='read')
  call PHYSICS_INPUT(lun)
  write(*,'(a,l1)') 'RESULT ds_enabled=', ds_enabled
  write(*,'(3a)')   'RESULT system_type=[', trim(adjustl(system_type)), ']'
  write(*,'(a,i0)') 'RESULT num_species=', num_species
  write(*,'(a,l1)') 'RESULT heat_transport=', heat_transport
  write(*,'(a,l1)') 'RESULT species_transport=', species_transport
  write(*,'(a,i0)') 'RESULT number_of_species=', number_of_species
end program
F

FFLAGS="-ffree-line-length-none -cpp -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -I$T/utilities -I$T/drivers -I$T/input"
( cd "$H"
  $FC $FFLAGS -c "$T/utilities/kinds.F90" &&
  $FC $FFLAGS -c "$T/utilities/string_utilities.F90" &&
  $FC $FFLAGS -c "$T/utilities/input_utilities.F90" &&
  $FC $FFLAGS -c stubs.F90 &&
  $FC $FFLAGS -c "$T/drivers/physics_module.F90" &&
  $FC $FFLAGS -c "$T/input/physics_input_module.F90" &&
  $FC $FFLAGS -c driver.F90 &&
  $FC -o driver *.o ) > "$SCRATCH/compile.log" 2>&1 || { cat "$SCRATCH/compile.log"; fail "harness compile failed"; }

run() { # deck -> prints output; returns exit status
  ( cd "$H" && ./driver "$1" ) 2>&1
}

expect_ok() { # name deck ds_enabled system_type num_species
  local out
  out=$(run "$2") || { echo "$out"; fail "$1: run aborted unexpectedly"; }
  grep -q "HARNESS-FATAL" <<<"$out" && { echo "$out"; fail "$1: fatal error"; }
  local e st ns
  e=$(sed -n 's/^RESULT ds_enabled=//p' <<<"$out")
  st=$(sed -n 's/^RESULT system_type=\[\(.*\)\]$/\1/p' <<<"$out" | tr 'A-Z' 'a-z')
  ns=$(sed -n 's/^RESULT num_species=//p' <<<"$out")
  [[ $e == "$3" ]] || { echo "$out"; fail "$1: ds_enabled=$e expected $3"; }
  [[ $st == "$4" ]] || { echo "$out"; fail "$1: system_type='$st' expected '$4'"; }
  [[ $ns == "$5" ]] || { echo "$out"; fail "$1: num_species=$ns expected $5"; }
  echo "ok: $1"
}

expect_disabled() { # name deck
  local out e
  out=$(run "$2") || { echo "$out"; fail "$1: run aborted unexpectedly"; }
  grep -q "HARNESS-FATAL" <<<"$out" && { echo "$out"; fail "$1: fatal error"; }
  e=$(sed -n 's/^RESULT ds_enabled=//p' <<<"$out")
  [[ $e == F ]] || { echo "$out"; fail "$1: ds_enabled=$e expected F"; }
  echo "ok: $1"
}

expect_fatal() { # name deck
  local out rc=0
  out=$(run "$2") || rc=$?
  if [[ $rc -eq 0 ]] && ! grep -q "HARNESS-FATAL" <<<"$out"; then
    echo "$out"; fail "$1: expected input to be rejected"
  fi
  grep -q "^RESULT" <<<"$out" && { echo "$out"; fail "$1: expected input to be rejected"; }
  echo "ok: $1 (rejected)"
}

D="$SCRATCH/decks"; mkdir -p "$D"
mk() { printf '&PHYSICS\n%b/\n' "$2" > "$D/$1.inp"; }
mk coupled1   "  heat_transport = .true.\n  species_transport = .true.\n  number_of_species = 1\n  fluid_flow = .false.\n"
mk coupled3   "  species_transport = .true.\n  heat_transport = .true.\n  number_of_species = 3\n  fluid_flow = .false.\n"
mk thermal    "  heat_transport = .true.\n  fluid_flow = .false.\n"
mk thermal_ns "  heat_transport = .true.\n  number_of_species = 4\n  fluid_flow = .false.\n"
mk species2   "  species_transport = .true.\n  number_of_species = 2\n  fluid_flow = .false.\n"
mk none       "  fluid_flow = .true.\n"
mk coupled_nosp "  heat_transport = .true.\n  species_transport = .true.\n  fluid_flow = .false.\n"
mk species_nosp "  species_transport = .true.\n  fluid_flow = .false.\n"
mk oldflag    "  heat_species_transport = .true.\n  number_of_species = 1\n  fluid_flow = .false.\n"

expect_ok    "coupled heat+species (1 species)" "$D/coupled1.inp"   T "thermal+species" 1
expect_ok    "coupled heat+species (3 species)" "$D/coupled3.inp"   T "thermal+species" 3
expect_ok    "heat only"                        "$D/thermal.inp"    T "thermal" 0
expect_ok    "heat only, number_of_species set" "$D/thermal_ns.inp" T "thermal" 0
expect_ok    "species only"                     "$D/species2.inp"   T "species" 2
expect_disabled "neither" "$D/none.inp"
expect_fatal "coupled without number_of_species" "$D/coupled_nosp.inp"
expect_fatal "species without number_of_species" "$D/species_nosp.inp"
expect_fatal "obsolete HEAT_SPECIES_TRANSPORT"   "$D/oldflag.inp"

############ 3. The ds3/ds6 test decks must request coupled transport with the two flags
for spec in "ds3 1" "ds6 2"; do
  set -- $spec
  deck="$SRC/test/$1/$1.inp"
  [[ -f $deck ]] || fail "missing $deck"
  expect_ok "test deck $1" "$deck" T "thermal+species" "$2"
done

echo PASS
