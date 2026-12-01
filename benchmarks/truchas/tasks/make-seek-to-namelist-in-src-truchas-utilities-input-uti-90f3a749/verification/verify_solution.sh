#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

if [[ -f "$SRC/src/truchas/utilities/input_utilities.F90" ]]; then
  TREE="$SRC"
elif [[ -f "$SRC/truchas/src/truchas/utilities/input_utilities.F90" ]]; then
  TREE="$SRC/truchas"
else
  fail "cannot locate src/truchas/utilities/input_utilities.F90 under $SRC"
fi
U="$TREE/src/truchas/utilities"

FC=""
for c in gfortran-11 gfortran; do
  if command -v "$c" >/dev/null 2>&1; then FC="$c"; break; fi
done
[[ -n "$FC" ]] || fail "no Fortran compiler found"

cat > "$SCRATCH/driver.F90" <<'EOF'
program seek_tab_test
  use input_utilities, only: seek_to_namelist
  implicit none
  integer :: x, status = 0
  namelist /foo/ x
  integer, parameter :: lun = 10
  character(*), parameter :: f = 'seek_tab_test.tmp'
  character, parameter :: T = achar(9)

  call begin()
  write(lun,'(a)') '&foo x=1 /'
  write(lun,'(a)') ' '
  write(lun,'(a)') ''
  write(lun,'(a)') '   &foo'
  write(lun,'(a)') 'x=2/'
  write(lun,'(a)') ' & foo x=3/'
  write(lun,'(a)') '&'
  write(lun,'(a)') 'random crap'
  write(lun,'(a)') 'foo &foo x=4/'
  write(lun,'(a)') '&bar x=5'
  write(lun,'(a)') '/'
  write(lun,'(a)') ' Thbbt'
  write(lun,'(a)') '&foo x=6/'
  call check('legacy1', [1,2,6])

  call begin()
  write(lun,'(a)') '&foobar x=1 /'
  write(lun,'(a)') '&&foo'
  write(lun,'(a)') ' x=2'
  write(lun,'(a)') ' /'
  write(lun,'(a)') ''
  write(lun,'(a)') '                                     &Foo x=3/'
  write(lun,'(a)') 'random crap'
  write(lun,'(a)') '&fOO x=4/'
  write(lun,'(a)') 'x=4'
  write(lun,'(a)') '/'
  write(lun,'(a)') ' Thbbt'
  write(lun,'(a)') '                    &fu x=6/'
  call check('legacy2', [3,4])

  call begin()
  write(lun,'(a)') T//'&foo x=11 /'
  write(lun,'(a)') T
  write(lun,'(a)') T//T//' '//T
  write(lun,'(a)') ' '//T//' '//T//'&FOO x=12/'
  write(lun,'(a)') T//'junk &foo x=99/'
  write(lun,'(a)') T//T//'&fOo'
  write(lun,'(a)') 'x=13/'
  call check('leading-tab', [11,12,13])

  call begin()
  write(lun,'(a)') '&foo'//T//'x=21/'
  write(lun,'(a)') '&foobar'//T//'x=98/'
  write(lun,'(a)') '&foo'//T
  write(lun,'(a)') 'x=22/'
  write(lun,'(a)') T//'&Foo'//T//T//'x=23 /'
  write(lun,'(a)') '  &foo'//T//' x=24'//T//'/'
  call check('trailing-tab', [21,22,23,24])

  call begin()
  write(lun,'(a)') '&'//T//'foo x=91/'
  write(lun,'(a)') T//'&'//T//'foo x=92/'
  write(lun,'(a)') T//'& foo x=93/'
  write(lun,'(a)') ' &'//T//' foo x=94/'
  write(lun,'(a)') T//'&foobar'//T//'x=95/'
  write(lun,'(a)') T//'&fo'//T//'x=96/'
  write(lun,'(a)') T//'x &foo x=97/'
  write(lun,'(a)') T//'&foo x=31/'
  write(lun,'(a)') '&'//T//'foo x=98/'
  call check('near-miss', [31])

  call begin()
  write(lun,'(a)') T//'&bar x=1/'
  write(lun,'(a)') '&'//T//'foo x=2/'
  call check('none', [integer::])

  if (status == 0) then
    write(*,'(a)') 'ALL-SEEK-TESTS-OK'
  else
    write(*,'(a)') 'SEEK-TESTS-FAILED'
  end if

contains

  subroutine begin()
    open(lun,file=f,action='write',position='rewind',status='replace')
  end subroutine

  subroutine check(label, expect)
    character(*), intent(in) :: label
    integer, intent(in) :: expect(:)
    logical :: found
    integer :: n, ios, got(20)
    close(lun)
    open(lun,file=f,action='read',position='rewind')
    n = 0
    do
      call seek_to_namelist(lun, 'foO', found, iostat=ios)
      if (ios /= 0) then
        write(*,'(3a,i0)') 'case ', label, ': unexpected iostat ', ios
        status = 1; exit
      end if
      if (.not.found) exit
      n = n + 1
      x = -1
      read(lun, nml=foo, iostat=ios)
      if (ios /= 0) then
        write(*,'(3a,i0)') 'case ', label, ': namelist read failed after seek, group ', n
        status = 1; exit
      end if
      if (n <= size(got)) got(n) = x
      if (n >= 20) exit
    end do
    close(lun)
    if (n /= size(expect)) then
      write(*,'(3a,i0,a,i0)') 'case ', label, ': expected ', size(expect), ' groups, found ', n
      status = 1
    else if (any(got(1:n) /= expect)) then
      write(*,'(3a,20(1x,i0))') 'case ', label, ': wrong values', got(1:n)
      status = 1
    else
      write(*,'(3a)') 'case ', label, ': ok'
    end if
  end subroutine

end program
EOF

cd "$SCRATCH" || fail "scratch"
for s in kinds string_utilities input_utilities; do
  "$FC" -cpp -I"$U" -I"$TREE/src/truchas" -c "$U/$s.F90" -o "$s.o" || fail "compile of $s.F90 failed"
done
"$FC" -cpp -c driver.F90 -o driver.o || fail "driver compile failed"
"$FC" kinds.o string_utilities.o input_utilities.o driver.o -o seek_tab_test || fail "link failed"

OUT="$(timeout 60 ./seek_tab_test 2>&1)"
echo "$OUT"
if grep -qx 'ALL-SEEK-TESTS-OK' <<<"$OUT"; then
  echo PASS
  exit 0
fi
echo FAIL
exit 1
