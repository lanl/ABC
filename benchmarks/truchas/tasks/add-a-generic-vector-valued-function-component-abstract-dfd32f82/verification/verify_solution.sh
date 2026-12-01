#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ -d "$SRC/truchas/src/truchas" ]]; then
  T="$SRC/truchas/src/truchas"
elif [[ -d "$SRC/src/truchas" ]]; then
  T="$SRC/src/truchas"
else
  fail "cannot locate src/truchas under $SRC"
fi

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
CMK="$T/functions/TruchasFiles.cmake"
[[ -f "$CMK" ]] || fail "missing functions/TruchasFiles.cmake"

# Extract every file listed in the functions TruchasFiles.cmake (registered sources).
mapfile -t LISTED < <(grep -oE 'functions/[A-Za-z0-9_]+\.F90' "$CMK" | sort -u)
CANDS=("$T/utilities/kinds.F90")
for f in "${LISTED[@]}"; do
  [[ -f "$T/$f" ]] && CANDS+=("$T/$f")
done

BLD="$SCRATCH/build"; mkdir -p "$BLD"; cd "$BLD"
FFLAGS=(-cpp -ffree-line-length-none -I"$T/utilities" -I"$TPL/lib" -I"$TPL/include" -J"$BLD" -I"$BLD")

# Iteratively compile registered sources until no further progress (dependency order unknown).
declare -A DONE
progress=1
while (( progress )); do
  progress=0
  for f in "${CANDS[@]}"; do
    [[ -n "${DONE[$f]:-}" ]] && continue
    o="$BLD/$(basename "${f%.F90}").o"
    if $FC "${FFLAGS[@]}" -c "$f" -o "$o" >/dev/null 2>&1; then
      DONE[$f]=1; progress=1
    fi
  done
done
OBJS=()
for f in "${!DONE[@]}"; do OBJS+=("$BLD/$(basename "${f%.F90}").o"); done

cat > "$BLD/stub_assert.f90" <<'F'
subroutine f90_assert(file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,a,a,i0)') 'ASSERTION FAILED: ', file, ':', line
  error stop 3
end subroutine
F

cat > "$BLD/vtest.f90" <<'F'
program vtest
  use kinds, only: r8
  use vector_func_factories
  use vector_func_class, only: vector_func_base => vector_func
  use const_vector_func_type, only: const_vector_func
  use tabular_vector_func_type, only: tabular_vector_func
  implicit none
  integer :: nfail = 0
  class(vector_func), pointer :: p
  class(vector_func), allocatable :: a
  type(const_vector_func) :: cf
  type(tabular_vector_func) :: tf
  real(r8) :: xt(4), yt(3,4), x2(2), y2(1,2), c(4), xs(9), ex(3)
  integer :: k, i

  ! ---------------- constant ----------------
  c = [1.5_r8, -2.0_r8, 0.0_r8, 7.25_r8]
  p => new_const_vector_func(c)
  call check_const(p, c, 'new_const')
  call alloc_const_vector_func(a, c(1:2))
  call check_const(a, c(1:2), 'alloc_const')
  deallocate(a)
  cf = const_vector_func(c(2:4))
  call check_const(cf, c(2:4), 'const ctor')
  deallocate(p)

  ! ---------------- tabular ----------------
  xt = [-1.0_r8, 0.5_r8, 2.0_r8, 6.0_r8]
  yt(:,1) = [ 1.0_r8, 10.0_r8, -3.0_r8]
  yt(:,2) = [ 4.0_r8,  0.0_r8,  2.0_r8]
  yt(:,3) = [ 2.0_r8, -5.0_r8,  8.0_r8]
  yt(:,4) = [-6.0_r8,  3.0_r8,  8.0_r8]
  xs = [-50.0_r8, -1.0_r8, -0.25_r8, 0.5_r8, 1.0_r8, 2.0_r8, 3.0_r8, 6.0_r8, 1.0e3_r8]

  p => new_tabular_vector_func(xt, yt)
  call check_tab(p, 'new_tabular')
  call alloc_tabular_vector_func(a, xt, yt)
  call check_tab(a, 'alloc_tabular')
  deallocate(a)
  tf = tabular_vector_func(xt, yt)
  call check_tab(tf, 'tabular ctor')
  deallocate(p)

  ! 1-component, 2-point table
  x2 = [0.0_r8, 4.0_r8]; y2(1,:) = [2.0_r8, -6.0_r8]
  call alloc_tabular_vector_func(a, x2, y2)
  if (a%dim /= 1) call bad('dim of 1x2 table')
  call expect(a, [-1.0_r8], [2.0_r8], '1x2 below')
  call expect(a, [1.0_r8], [0.0_r8], '1x2 interior')
  call expect(a, [3.0_r8], [-4.0_r8], '1x2 interior b')
  call expect(a, [9.0_r8], [-6.0_r8], '1x2 above')

  if (nfail > 0) then
    write(*,'(a,i0)') 'FAILURES: ', nfail
    error stop 1
  end if
  write(*,'(a)') 'ALL VECTOR_FUNC CHECKS OK'

contains

  subroutine bad(msg)
    character(*), intent(in) :: msg
    nfail = nfail + 1
    write(*,'(2a)') 'FAILED: ', msg
  end subroutine

  subroutine check_const(f, cv, tag)
    class(vector_func_base), intent(in) :: f
    real(r8), intent(in) :: cv(:)
    character(*), intent(in) :: tag
    if (f%dim /= size(cv)) call bad(tag//' dim')
    call expect(f, [0.0_r8], cv, tag//' x=0')
    call expect(f, [-3.5_r8, 2.0_r8, 9.0_r8], cv, tag//' x=3vec')
    call expect(f, [1.0e10_r8], cv, tag//' x=big')
  end subroutine

  subroutine check_tab(f, tag)
    class(vector_func_base), intent(in) :: f
    character(*), intent(in) :: tag
    integer :: k, j
    real(r8) :: e(3), s
    if (f%dim /= 3) call bad(tag//' dim')
    do k = 1, size(xs)
      if (xs(k) <= xt(1)) then
        e = yt(:,1)
      else if (xs(k) >= xt(4)) then
        e = yt(:,4)
      else
        do j = 1, 3
          if (xs(k) <= xt(j+1)) exit
        end do
        s = (xs(k) - xt(j)) / (xt(j+1) - xt(j))
        e = (1.0_r8 - s)*yt(:,j) + s*yt(:,j+1)
      end if
      call expect(f, [xs(k)], e, tag)
      call expect(f, [xs(k), 123.0_r8, -7.0_r8], e, tag//' (extra x comps)')
    end do
    ! hard-coded spot values
    call expect(f, [-0.25_r8], [2.5_r8, 5.0_r8, -0.5_r8], tag//' spot1')
    call expect(f, [1.0_r8], [10.0_r8/3.0_r8, -5.0_r8/3.0_r8, 4.0_r8], tag//' spot2')
    call expect(f, [3.0_r8], [0.0_r8, -3.0_r8, 8.0_r8], tag//' spot3')
  end subroutine

  subroutine expect(f, x, e, tag)
    class(vector_func_base), intent(in) :: f
    real(r8), intent(in) :: x(:), e(:)
    character(*), intent(in) :: tag
    real(r8), allocatable :: v(:)
    real(r8) :: vc
    integer :: i
    v = f%eval(x)
    if (size(v) /= size(e)) then
      call bad(tag//' eval size'); return
    end if
    do i = 1, size(e)
      if (.not.close(v(i), e(i))) then
        call bad(tag//' eval'); write(*,*) '  x=',x(1),' i=',i,' got',v(i),' want',e(i)
      end if
      vc = f%eval_comp(i, x)
      if (.not.close(vc, e(i))) then
        call bad(tag//' eval_comp'); write(*,*) '  x=',x(1),' i=',i,' got',vc,' want',e(i)
      end if
    end do
  end subroutine

  logical function close(a, b)
    real(r8), intent(in) :: a, b
    close = abs(a-b) <= 1.0e-12_r8 * max(1.0_r8, abs(b))
  end function

end program
F

LIBS=()
[[ -f "$TPL/lib/libpetaca.so" ]] && LIBS=(-L"$TPL/lib" -Wl,-rpath,"$TPL/lib" -lpetaca)

if ! $FC "${FFLAGS[@]}" -c "$BLD/vtest.f90" -o "$BLD/vtest.o" > "$BLD/vtest.log" 2>&1; then
  cat "$BLD/vtest.log" | head -40
  fail "test program does not compile against the registered vector function modules"
fi
$FC "${FFLAGS[@]}" -c "$BLD/stub_assert.f90" -o "$BLD/stub_assert.o" || fail "stub compile"

# Link only objects needed: try all compiled objects; fall back to vector-related ones on failure.
if ! $FC -o "$BLD/vtest" "$BLD/vtest.o" "$BLD/stub_assert.o" "${OBJS[@]}" "${LIBS[@]}" > "$BLD/link.log" 2>&1; then
  VOBJS=("$BLD/kinds.o")
  for o in "${OBJS[@]}"; do
    nm "$o" 2>/dev/null | grep -qi 'vector' && VOBJS+=("$o")
  done
  if ! $FC -o "$BLD/vtest" "$BLD/vtest.o" "$BLD/stub_assert.o" $(printf '%s\n' "${VOBJS[@]}" | sort -u) "${LIBS[@]}" > "$BLD/link2.log" 2>&1; then
    head -40 "$BLD/link2.log"
    fail "link failed"
  fi
fi

if ! timeout 60 "$BLD/vtest"; then
  fail "behavioural checks failed"
fi
echo PASS
