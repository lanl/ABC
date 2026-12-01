#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v "$FC" >/dev/null 2>&1 || FC=gfortran
command -v "$FC" >/dev/null 2>&1 || fail "no Fortran compiler"

T="$SRC/src/truchas"
FUNC="$T/functions"
UTIL="$T/utilities"
[[ -d $FUNC && -f $UTIL/kinds.F90 && -f $UTIL/f90_assert.fpp ]] || fail "source tree layout not found under $SRC"

B="$SCRATCH/build"; mkdir -p "$B"
LDFLAGS_=(-L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib -lpetaca)
FFLAGS=(-cpp -DNDEBUG -ffree-line-length-none -O0 -fno-fast-math -I"$UTIL" -I"$FUNC" -I/opt/truchas-tpl/lib -J"$B" -I"$B")

# ---------------------------------------------------------------- stubs
cat > "$SCRATCH/stub_assert.F90" <<'EOF'
subroutine f90_assert (file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'STUB_ASSERT_FAILED ', file, ':', line
  error stop 9
end subroutine
EOF
cat > "$SCRATCH/stub_pc.F90" <<'EOF'
module parallel_communication
  implicit none
  private
  public :: broadcast
  logical, public, save :: is_IOP = .true.
  integer, public, save :: nPE = 1, this_PE = 1, IO_PE = 1
contains
  subroutine broadcast (x)
    type(*), dimension(..), intent(inout) :: x
  end subroutine
end module
EOF
cat > "$SCRATCH/stub_tls.F90" <<'EOF'
module truchas_logging_services
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_panic
contains
  subroutine TLS_info (message)
    character(*), intent(in) :: message
  end subroutine
  subroutine TLS_warn (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUB_TLS_WARN: ' // message
  end subroutine
  subroutine TLS_error (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUB_TLS_ERROR: ' // message
  end subroutine
  subroutine TLS_fatal (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUB_TLS_FATAL: ' // message
    flush(6)
    stop 3
  end subroutine
  subroutine TLS_panic (message)
    character(*), intent(in) :: message
    write(*,'(a)') 'STUB_TLS_FATAL: ' // message
    flush(6)
    stop 3
  end subroutine
end module
EOF

# ---------------------------------------------------------------- compile function library
compile_set() {  # repeatedly compile files until no progress (dependency order unknown)
  local -a pending=("$@") next
  local progress=1
  while (( ${#pending[@]} > 0 && progress )); do
    progress=0; next=()
    for f in "${pending[@]}"; do
      local o="$B/$(basename "${f%.*}").o"
      if "$FC" "${FFLAGS[@]}" -c "$f" -o "$o" >"$B/$(basename "$f").log" 2>&1; then
        progress=1; OBJS+=("$o")
      else
        next+=("$f")
      fi
    done
    pending=("${next[@]+"${next[@]}"}")
  done
  if (( ${#pending[@]} > 0 )); then
    for f in "${pending[@]}"; do echo "verify: failed to compile $f"; cat "$B/$(basename "$f").log" | head -40; done
    return 1
  fi
}

OBJS=()
LIBSRC=("$UTIL/kinds.F90" "$UTIL/string_utilities.F90" "$UTIL/input_utilities.F90" "$SCRATCH/stub_assert.F90" "$SCRATCH/stub_pc.F90" "$SCRATCH/stub_tls.F90")
for f in "$FUNC"/*.F90 "$FUNC"/*.f90; do
  [[ -f $f ]] || continue
  case "$(basename "$f")" in
    function_namelist.F90|dl_scalar_func_type.F90) continue ;;
  esac
  LIBSRC+=("$f")
done
compile_set "${LIBSRC[@]}" || fail "function modules do not compile"

# ---------------------------------------------------------------- driver 1: antiderivative / product
cat > "$SCRATCH/drv_ad.F90" <<'EOF'
program drv_ad
  use kinds, only: r8
  use scalar_func_class
  use scalar_func_factories
  use scalar_func_tools
  implicit none
  integer :: nfail = 0

  call test_basic
  call test_shifted_ref
  call test_ref_outside
  call test_many_intervals
  call test_two_points
  call test_dim
  call test_products
  call test_existing

  if (nfail == 0) then
    write(*,'(a)') 'DRIVER_ALL_OK'
  else
    write(*,'(a,i0)') 'DRIVER_FAILURES ', nfail
  end if

contains

  subroutine check (label, got, expect)
    character(*), intent(in) :: label
    real(r8), intent(in) :: got, expect
    if (.not.(abs(got-expect) <= 1.0e-12_r8*max(1.0_r8,abs(expect)))) then
      nfail = nfail + 1
      write(*,'(a,a,2(1x,es24.16))') 'MISMATCH ', label, got, expect
    end if
  end subroutine

  !! Independent reference: integral from xt(1) to x of the tabular function
  !! (linear interpolation inside, constant end values outside).
  real(r8) function ref_int (xt, yt, x) result (s)
    real(r8), intent(in) :: xt(:), yt(:), x
    integer :: j, n
    real(r8) :: a, b, fa, fb
    n = size(xt)
    s = 0
    if (x <= xt(1)) then
      s = yt(1)*(x - xt(1)); return
    end if
    do j = 1, n-1
      a = xt(j); b = min(x, xt(j+1))
      if (b <= a) exit
      fa = yt(j)
      fb = yt(j) + (yt(j+1)-yt(j))*(b-a)/(xt(j+1)-xt(j))
      s = s + 0.5_r8*(fa+fb)*(b-a)
    end do
    if (x > xt(n)) s = s + yt(n)*(x - xt(n))
  end function

  subroutine get_ad (xt, yt, x0, g0, g, dim)
    real(r8), intent(in) :: xt(:), yt(:), x0, g0
    class(scalar_func), allocatable, intent(out) :: g
    integer, intent(in), optional :: dim
    class(scalar_func), allocatable :: f
    integer :: stat
    character(:), allocatable :: errmsg
    call alloc_tabular_scalar_func (f, xt, yt, dim)
    call alloc_scalar_func_antideriv (f, x0, g0, g, stat, errmsg)
    if (stat /= 0) then
      write(*,'(a)') 'ANTIDERIV_STAT_NONZERO'
      if (allocated(errmsg)) write(*,'(a)') errmsg
      nfail = nfail + 100
      stop 2
    end if
    if (.not.allocated(g)) then
      write(*,'(a)') 'ANTIDERIV_NOT_ALLOCATED'
      stop 2
    end if
  end subroutine

  subroutine sweep (label, g, xt, yt, x0, g0, scale)
    character(*), intent(in) :: label
    class(scalar_func), intent(in) :: g
    real(r8), intent(in) :: xt(:), yt(:), x0, g0, scale
    real(r8) :: lo, hi, x
    integer :: k, n
    n = size(xt)
    lo = xt(1) - 0.75_r8*(xt(n)-xt(1)) - 1.0_r8
    hi = xt(n) + 0.75_r8*(xt(n)-xt(1)) + 1.0_r8
    do k = 0, 400
      x = lo + (hi-lo)*k/400.0_r8
      call check (label//'-sweep', g%eval([x]), scale*(g0 + ref_int(xt,yt,x) - ref_int(xt,yt,x0)))
    end do
    do k = 1, n
      call check (label//'-node', g%eval([xt(k)]), scale*(g0 + ref_int(xt,yt,xt(k)) - ref_int(xt,yt,x0)))
    end do
    call check (label//'-x0', g%eval([x0]), scale*g0)
  end subroutine

  subroutine test_basic
    class(scalar_func), allocatable :: g
    real(r8) :: xt(3) = [0.0_r8, 1.0_r8, 3.0_r8], yt(3) = [1.0_r8, 2.0_r8, 4.0_r8]
    call get_ad (xt, yt, 0.0_r8, 0.0_r8, g)
    call check ('b1', g%eval([1.0_r8]), 1.5_r8)
    call check ('b2', g%eval([2.0_r8]), 4.0_r8)
    call check ('b3', g%eval([3.0_r8]), 7.5_r8)
    call check ('b4', g%eval([0.5_r8]), 0.625_r8)
    call check ('b5', g%eval([-1.0_r8]), -1.0_r8)
    call check ('b6', g%eval([4.0_r8]), 11.5_r8)
    call check ('b7', g%eval([0.0_r8]), 0.0_r8)
    call sweep ('basic', g, xt, yt, 0.0_r8, 0.0_r8, 1.0_r8)
  end subroutine

  subroutine test_shifted_ref
    class(scalar_func), allocatable :: g
    real(r8) :: xt(4) = [300.0_r8, 400.0_r8, 650.0_r8, 1000.0_r8]
    real(r8) :: yt(4) = [450.0_r8, 520.0_r8, 610.0_r8, 590.0_r8]
    call get_ad (xt, yt, 512.5_r8, 1.25e5_r8, g)
    call sweep ('shifted', g, xt, yt, 512.5_r8, 1.25e5_r8, 1.0_r8)
  end subroutine

  subroutine test_ref_outside
    class(scalar_func), allocatable :: g
    real(r8) :: xt(3) = [1.0_r8, 2.0_r8, 5.0_r8], yt(3) = [3.0_r8, -1.0_r8, 2.0_r8]
    call get_ad (xt, yt, -2.0_r8, 7.0_r8, g)
    call sweep ('outlo', g, xt, yt, -2.0_r8, 7.0_r8, 1.0_r8)
    deallocate(g)
    call get_ad (xt, yt, 9.5_r8, -4.0_r8, g)
    call sweep ('outhi', g, xt, yt, 9.5_r8, -4.0_r8, 1.0_r8)
  end subroutine

  subroutine test_many_intervals
    class(scalar_func), allocatable :: g
    integer, parameter :: n = 37
    real(r8) :: xt(n), yt(n)
    integer :: j
    xt(1) = -3.0_r8
    do j = 2, n
      xt(j) = xt(j-1) + 0.1_r8 + 0.37_r8*modulo(7*j,5)
    end do
    do j = 1, n
      yt(j) = 2.0_r8 + sin(0.9_r8*j) + 0.05_r8*j
    end do
    call get_ad (xt, yt, xt(11), 3.5_r8, g)
    call sweep ('many', g, xt, yt, xt(11), 3.5_r8, 1.0_r8)
    deallocate(g)
    call get_ad (xt, yt, 0.5_r8*(xt(20)+xt(21)) + 0.01_r8, 0.0_r8, g)
    call sweep ('many2', g, xt, yt, 0.5_r8*(xt(20)+xt(21)) + 0.01_r8, 0.0_r8, 1.0_r8)
  end subroutine

  subroutine test_two_points
    class(scalar_func), allocatable :: g
    real(r8) :: xt(2) = [10.0_r8, 20.0_r8], yt(2) = [5.0_r8, 1.0_r8]
    call get_ad (xt, yt, 15.0_r8, 2.0_r8, g)
    call sweep ('two', g, xt, yt, 15.0_r8, 2.0_r8, 1.0_r8)
  end subroutine

  subroutine test_dim
    class(scalar_func), allocatable :: g
    real(r8) :: xt(3) = [0.0_r8, 1.0_r8, 3.0_r8], yt(3) = [1.0_r8, 2.0_r8, 4.0_r8]
    real(r8) :: x
    integer :: k
    call get_ad (xt, yt, 0.0_r8, 0.0_r8, g, dim=2)
    do k = 0, 40
      x = -2.0_r8 + 0.15_r8*k
      call check ('dim2', g%eval([99.0_r8, x, -7.0_r8]), ref_int(xt,yt,x) - ref_int(xt,yt,0.0_r8))
    end do
  end subroutine

  subroutine test_products
    class(scalar_func), allocatable :: f, g, c, fg
    integer :: stat, k
    character(:), allocatable :: errmsg
    real(r8) :: xt(4) = [0.0_r8, 1.0_r8, 3.0_r8, 4.5_r8], yt(4) = [1.0_r8, 2.0_r8, 4.0_r8, 3.0_r8]
    real(r8) :: x
    call alloc_tabular_scalar_func (f, xt, yt)
    call alloc_const_scalar_func (c, 7.25_r8)
    !! const * tabular
    call alloc_scalar_func_product (c, f, fg, stat, errmsg)
    if (stat /= 0 .or. .not.allocated(fg)) then
      write(*,'(a)') 'PRODUCT_TABULAR_FAILED'; nfail = nfail + 1
    else
      do k = 0, 60
        x = -1.0_r8 + 0.1_r8*k
        call check ('prod-tab', fg%eval([x]), 7.25_r8*f%eval([x]))
      end do
      call check ('prod-tab-orig', f%eval([2.0_r8]), 3.0_r8)
    end if
    if (allocated(fg)) deallocate(fg)
    !! const * antiderivative
    call get_ad (xt, yt, 0.5_r8, 2.0_r8, g)
    call alloc_scalar_func_product (c, g, fg, stat, errmsg)
    if (stat /= 0 .or. .not.allocated(fg)) then
      write(*,'(a)') 'PRODUCT_ANTIDERIV_FAILED'; nfail = nfail + 1
    else
      call sweep ('prod-ad', fg, xt, yt, 0.5_r8, 2.0_r8, 7.25_r8)
      call sweep ('prod-ad-orig', g, xt, yt, 0.5_r8, 2.0_r8, 1.0_r8)
    end if
  end subroutine

  subroutine test_existing
    class(scalar_func), allocatable :: f, g
    integer :: stat
    character(:), allocatable :: errmsg
    call alloc_const_scalar_func (f, 3.0_r8)
    call alloc_scalar_func_antideriv (f, 2.0_r8, 1.0_r8, g, stat, errmsg)
    if (stat /= 0) then
      nfail = nfail + 1; write(*,'(a)') 'CONST_ANTIDERIV_BROKEN'
    else
      call check ('const-ad', g%eval([5.0_r8]), 10.0_r8)
    end if
    deallocate(f, g)
    call alloc_poly_scalar_func (f, [2.0_r8, 6.0_r8], [0, 2])
    call alloc_scalar_func_antideriv (f, 0.0_r8, 0.0_r8, g, stat, errmsg)
    if (stat /= 0) then
      nfail = nfail + 1; write(*,'(a)') 'POLY_ANTIDERIV_BROKEN'
    else
      call check ('poly-ad', g%eval([2.0_r8]), 20.0_r8)
    end if
  end subroutine

end program
EOF

"$FC" "${FFLAGS[@]}" "$SCRATCH/drv_ad.F90" "${OBJS[@]}" -o "$B/drv_ad" "${LDFLAGS_[@]}" >"$B/drv_ad.log" 2>&1 \
  || { cat "$B/drv_ad.log" | head -40; fail "antiderivative driver does not compile/link"; }
OUT="$(cd "$B" && timeout 120 ./drv_ad 2>&1)"; RC=$?
echo "$OUT" | head -60
if [[ $RC -ne 0 ]] || ! grep -qx 'DRIVER_ALL_OK' <<<"$OUT"; then
  fail "antiderivative/product checks failed (rc=$RC)"
fi

# ---------------------------------------------------------------- driver 2: FUNCTION namelist
NLOBJS=("${OBJS[@]}")
OBJS=()
compile_set "$FUNC/function_namelist.F90" \
  || fail "function_namelist.F90 does not compile"
NLOBJS+=("${OBJS[@]}")

cat > "$SCRATCH/drv_nl.F90" <<'EOF'
program drv_nl
  use kinds, only: r8
  use scalar_func_class
  use function_namelist
  implicit none
  character(256) :: fname
  class(scalar_func), allocatable :: f
  integer :: lun
  call get_command_argument (1, fname)
  open(newunit=lun, file=trim(fname), action='read', status='old')
  call read_function_namelists (lun)
  call lookup_func ('tab', f)
  if (.not.allocated(f)) then
    write(*,'(a)') 'NAMELIST_NO_FUNC'
  else
    write(*,'(a,es24.16)') 'NAMELIST_ACCEPTED ', f%eval([0.5_r8])
  end if
end program
EOF
"$FC" "${FFLAGS[@]}" "$SCRATCH/drv_nl.F90" "${NLOBJS[@]}" -o "$B/drv_nl" "${LDFLAGS_[@]}" >"$B/drv_nl.log" 2>&1 \
  || { cat "$B/drv_nl.log" | head -40; fail "namelist driver does not compile/link"; }

cat > "$B/two.inp" <<'EOF'
&FUNCTION
  name = 'tab'
  type = 'tabular'
  tabular_data = 0.0, 1.0,
                 1.0, 3.0
/
EOF
cat > "$B/one.inp" <<'EOF'
&FUNCTION
  name = 'tab'
  type = 'tabular'
  tabular_data = 0.0, 1.0
/
EOF

OUT2="$(cd "$B" && timeout 60 ./drv_nl two.inp 2>&1)"; RC2=$?
echo "$OUT2"
[[ $RC2 -eq 0 ]] && grep -q '^NAMELIST_ACCEPTED' <<<"$OUT2" && ! grep -q 'STUB_TLS_FATAL' <<<"$OUT2" \
  || fail "valid two-point TABULAR_DATA was not accepted"
V=$(grep '^NAMELIST_ACCEPTED' <<<"$OUT2" | awk '{print $2}')
python3 -c "import sys; v=float('$V'); sys.exit(0 if abs(v-2.0)<1e-12 else 1)" \
  || fail "two-point tabular function evaluates incorrectly"

OUT1="$(cd "$B" && timeout 60 ./drv_nl one.inp 2>&1)"; RC1=$?
echo "$OUT1"
if [[ $RC1 -ne 0 ]] && ! grep -q '^NAMELIST_ACCEPTED' <<<"$OUT1"; then
  :
else
  fail "single-point TABULAR_DATA was not rejected with a fatal error"
fi

echo PASS
