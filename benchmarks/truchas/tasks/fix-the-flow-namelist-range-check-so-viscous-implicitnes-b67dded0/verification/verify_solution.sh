#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/truchas/flow" && ! -d "$SRC/src/truchas/flow" ]]; then SRC="$SRC/truchas"; fi
S="$SRC/src/truchas"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
cd "$SCRATCH"
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
FC=gfortran-11; command -v $FC >/dev/null || FC=gfortran

fail() { echo "reason: $*"; echo FAIL; exit 1; }

for f in utilities/kinds.F90 utilities/string_utilities.F90 utilities/input_utilities.F90 flow/flow_namelist.F90; do
  [[ -f "$S/$f" ]] || fail "missing source $S/$f"
done

cat > stubs.F90 <<'EOF'
module parallel_communication
  implicit none
  logical, parameter :: is_IOP = .true.
  integer, parameter :: nPE = 1, this_PE = 1
  interface broadcast
    module procedure b_l, b_i, b_i1, b_r, b_r1, b_c, b_l1
  end interface
contains
  subroutine b_l(x); logical :: x; end subroutine
  subroutine b_l1(x); logical :: x(:); end subroutine
  subroutine b_i(x); integer :: x; end subroutine
  subroutine b_i1(x); integer :: x(:); end subroutine
  subroutine b_r(x); real(kind(1.0d0)) :: x; end subroutine
  subroutine b_r1(x); real(kind(1.0d0)) :: x(:); end subroutine
  subroutine b_c(x); character(*) :: x; end subroutine
end module
module parameter_module
  implicit none
  integer :: nmat = 1
end module
module truchas_logging_services
  implicit none
contains
  subroutine TLS_info(msg)
    character(*), intent(in) :: msg
  end subroutine
  subroutine TLS_warn(msg)
    character(*), intent(in) :: msg
  end subroutine
  subroutine TLS_error(msg)
    character(*), intent(in) :: msg
    write(*,'(a)') 'VERIFY_FATAL: '//msg
    stop 3
  end subroutine
  subroutine TLS_fatal(msg)
    character(*), intent(in) :: msg
    write(*,'(a)') 'VERIFY_FATAL: '//msg
    stop 3
  end subroutine
end module
EOF
cat > driver.F90 <<'EOF'
program driver
  use,intrinsic :: iso_fortran_env, only: r8 => real64
  use parameter_list_type
  use flow_namelist
  implicit none
  integer :: lun, stat
  real(r8) :: v
  type(parameter_list), pointer :: plist
  character(256) :: fname, key
  call get_command_argument(1, fname)
  call get_command_argument(2, key)
  open(newunit=lun, file=trim(fname), action='read', status='old')
  call read_flow_namelist(lun)
  plist => params%sublist('options')
  if (plist%is_parameter(trim(key))) then
    call plist%get(trim(key), v, stat=stat)
    if (stat /= 0) then
      write(*,'(a)') 'VERIFY_VAL: BADTYPE'
    else
      write(*,'(a,es25.16)') 'VERIFY_VAL: ', v
    end if
  else
    write(*,'(a)') 'VERIFY_VAL: UNSET'
  end if
  write(*,'(a)') 'VERIFY_OK'
end program
EOF

$FC -ffree-line-length-none -cpp -I"$TPL/lib" -o drv stubs.F90 \
  "$S/utilities/kinds.F90" "$S/utilities/string_utilities.F90" \
  "$S/utilities/input_utilities.F90" "$S/flow/flow_namelist.F90" driver.F90 \
  -L"$TPL/lib" -lpetaca -Wl,-rpath,"$TPL/lib" > build.log 2>&1 || { cat build.log; fail "harness compile of flow_namelist.F90 failed"; }

# run_case <name> <namelist body> <key>; sets OUT, RC
run_case() {
  printf '&FLOW\n%s\n/\n' "$2" > "$1.inp"
  OUT="$(./drv "$1.inp" "$3" 2>&1)"; RC=$?
}
expect_accept() { # name body key expected
  run_case "$1" "$2" "$3"
  if [[ $RC -ne 0 ]] || ! grep -q '^VERIFY_OK' <<<"$OUT"; then echo "$OUT"; fail "$1: expected acceptance"; fi
  local got; got="$(sed -n 's/^VERIFY_VAL: *//p' <<<"$OUT")"
  if [[ "$4" == UNSET ]]; then
    [[ "$got" == UNSET ]] || fail "$1: expected parameter unset, got $got"
  else
    python3 - "$got" "$4" <<'PY' || fail "$1: value mismatch (got $got, want $4)"
import sys
try:
    g=float(sys.argv[1]); w=float(sys.argv[2])
except Exception: sys.exit(1)
sys.exit(0 if abs(g-w)<=1e-14 else 1)
PY
  fi
  echo "ok: $1 accepted ($got)"
}
expect_reject() {
  run_case "$1" "$2" "$3"
  if [[ $RC -eq 0 ]] && grep -q '^VERIFY_OK' <<<"$OUT"; then echo "$OUT"; fail "$1: expected fatal rejection"; fi
  echo "ok: $1 rejected"
}

VI='viscous implicitness'
SI='solidify implicitness'
expect_accept vi_zero      'viscous_implicitness = 0.0' "$VI" 0.0
expect_accept vi_zero_int  'viscous_implicitness = 0'   "$VI" 0.0
expect_accept vi_half      'viscous_implicitness = 0.5' "$VI" 0.5
expect_accept vi_one       'viscous_implicitness = 1.0' "$VI" 1.0
expect_accept vi_small     'viscous_implicitness = 1.0e-12' "$VI" 1.0e-12
expect_accept vi_unset     'inviscid = .false.' "$VI" UNSET
expect_accept vi_zero_mix  $'viscous_implicitness = 0.0\nsolidify_implicitness = 0.25\nviscous_number = 0.5' "$VI" 0.0
expect_accept si_mix       $'viscous_implicitness = 0.0\nsolidify_implicitness = 0.25' "$SI" 0.25
expect_reject vi_neg       'viscous_implicitness = -0.1' "$VI"
expect_reject vi_negtiny   'viscous_implicitness = -1.0e-10' "$VI"
expect_reject vi_negone    'viscous_implicitness = -1.0' "$VI"
expect_reject vi_big       'viscous_implicitness = 1.5' "$VI"
expect_reject vi_bigtiny   'viscous_implicitness = 1.0000001' "$VI"
expect_accept si_one       'solidify_implicitness = 1.0' "$SI" 1.0
expect_reject si_zero      'solidify_implicitness = 0.0' "$SI"
expect_reject si_big       'solidify_implicitness = 1.5' "$SI"
expect_reject cn_zero      'courant_number = 0.0' "$VI"
expect_accept vn_zero      'viscous_number = 0.0' "$VI" UNSET

echo PASS
exit 0
