#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ -f "$SRC/src/truchas/functions/tabular_scalar_func_type.F90" ]]; then
  T="$SRC/src/truchas"
elif [[ -f "$SRC/truchas/src/truchas/functions/tabular_scalar_func_type.F90" ]]; then
  T="$SRC/truchas/src/truchas"
else
  fail "cannot locate Truchas source tree under $SRC"
fi

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
cd "$SCRATCH" || fail "no scratch"
mkdir inc
cp "$T/utilities/f90_assert.fpp" inc/ 2>/dev/null || fail "missing f90_assert.fpp"
FFLAGS="-cpp -O0 -fimplicit-none -ffree-line-length-none -Iinc -I$T/utilities -I$T/functions -J. -I. -I/opt/truchas-tpl/lib"
LIBS="-L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib -lpetaca"

# ---------------- stubs ----------------
cat > stubs_assert.F90 <<'EOF'
subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  write(*,'(a,i0)') 'VERIFY_ASSERTION_FAILED: '//file//':', line
  error stop 3
end subroutine
EOF
cat > stubs_pc.F90 <<'EOF'
module parallel_communication
  implicit none
  private
  public :: broadcast, is_IOP, nPE, this_PE, IO_PE, global_any, global_all
  logical, save :: is_IOP = .true.
  integer, save :: nPE = 1, this_PE = 1, IO_PE = 1
  interface broadcast
    module procedure bcast_any
  end interface
  interface global_any
    module procedure gany0, gany1
  end interface
  interface global_all
    module procedure gall0, gall1
  end interface
contains
  subroutine bcast_any(x)
    type(*), dimension(..), intent(inout) :: x
  end subroutine
  logical function gany0(a); logical, intent(in) :: a; gany0 = a; end function
  logical function gany1(a); logical, intent(in) :: a(:); gany1 = any(a); end function
  logical function gall0(a); logical, intent(in) :: a; gall0 = a; end function
  logical function gall1(a); logical, intent(in) :: a(:); gall1 = all(a); end function
end module
EOF
cat > stubs_tls.F90 <<'EOF'
module truchas_logging_services
  implicit none
  private
  public :: TLS_info, TLS_warn, TLS_error, TLS_fatal, TLS_panic, TLS_exit
  public :: TLS_fatal_if_any, TLS_fatal_if_IOP, TLS_debug
  interface TLS_info
    module procedure info_s, info_a
  end interface
  interface TLS_warn
    module procedure warn_s, warn_a
  end interface
  interface TLS_error
    module procedure err_s, err_a
  end interface
contains
  subroutine info_s(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'VINFO: '//trim(message)
  end subroutine
  subroutine info_a(message)
    character(*), intent(in) :: message(:)
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'VINFO: '//trim(message(j))
    end do
  end subroutine
  subroutine warn_s(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'VWARN: '//trim(message)
  end subroutine
  subroutine warn_a(message)
    character(*), intent(in) :: message(:)
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'VWARN: '//trim(message(j))
    end do
  end subroutine
  subroutine err_s(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'VERROR: '//trim(message)
  end subroutine
  subroutine err_a(message)
    character(*), intent(in) :: message(:)
    integer :: j
    do j = 1, size(message)
      write(*,'(a)') 'VERROR: '//trim(message(j))
    end do
  end subroutine
  subroutine TLS_fatal(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'VFATAL: '//trim(message)
    error stop 7
  end subroutine
  subroutine TLS_panic(message)
    character(*), intent(in) :: message
    write(*,'(a)') 'VFATAL: '//trim(message)
    error stop 7
  end subroutine
  subroutine TLS_exit
    error stop 7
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
  subroutine TLS_debug(message)
    character(*), intent(in) :: message
  end subroutine
end module
EOF

# ---------------- compile sources (fixed-point over dependency order) ----------------
SRCS=(stubs_pc.F90 stubs_tls.F90 "$T/utilities/kinds.F90" "$T/utilities/string_utilities.F90" "$T/utilities/input_utilities.F90")
for f in "$T"/functions/*.F90; do
  case "$(basename "$f")" in
    dl_scalar_func_type.F90) continue ;;
  esac
  SRCS+=("$f")
done
$FC $FFLAGS -c stubs_assert.F90 -o stubs_assert.o >/dev/null 2>&1 || fail "stub compile failed"
OBJS=(stubs_assert.o)
pending=("${SRCS[@]}")
i=0
while (( ${#pending[@]} > 0 )); do
  progress=0; next=()
  for f in "${pending[@]}"; do
    i=$((i+1)); o="obj_$i.o"
    if $FC $FFLAGS -c "$f" -o "$o" > "log_$i.txt" 2>&1; then
      OBJS+=("$o"); progress=1
    else
      next+=("$f")
    fi
  done
  pending=("${next[@]+"${next[@]}"}")
  if (( progress == 0 && ${#pending[@]} > 0 )); then
    for f in "${pending[@]}"; do echo "verify: note: could not compile $f"; done
    break
  fi
done

# ---------------- API driver ----------------
cat > api_driver.F90 <<'EOF'
program api_driver
  use kinds, only: r8
  use scalar_func_class
  use tabular_scalar_func_type
  use scalar_func_factories
  use scalar_func_tools
  use const_scalar_func_type
  implicit none
  character(len=256) :: line
  integer :: ios, nt, np, j, k, stat
  real(r8), allocatable :: x(:), y(:), q(:)
  type(tabular_scalar_func) :: tf, tl
  class(scalar_func), allocatable :: fa, fc, fp, g
  class(scalar_func), pointer :: fn
  character(:), allocatable :: errmsg

  open(10, file='tables.txt', status='old', action='read')
  read(10,*) nt
  do k = 1, nt
    read(10,*) np
    allocate(x(np), y(np))
    read(10,*) x
    read(10,*) y
    read(10,*) j
    allocate(q(j))
    read(10,*) q
    tf = tabular_scalar_func(x, y, smooth=.true.)
    tl = tabular_scalar_func(x, y, smooth=.false.)
    call alloc_tabular_scalar_func(fa, x, y, 2, .true.)
    fn => new_tabular_scalar_func(x, y, smooth=.true.)
    do j = 1, size(q)
      write(*,'(a,i0,1x,i0,4(1x,es24.16))') 'S ', k, j, tf%eval([q(j)]), &
          tl%eval([q(j)]), fa%eval([-7.0_r8, q(j)]), fn%eval([q(j)])
    end do
    !! product with constant 2.5
    call alloc_const_scalar_func(fc, 2.5_r8)
    call alloc_tabular_scalar_func(fp, x, y, smooth=.true.)
    call alloc_scalar_func_product(fc, fp, g, stat, errmsg)
    if (stat /= 0) then
      write(*,'(a,i0)') 'PRODSTAT ', stat
    else
      do j = 1, size(q)
        write(*,'(a,i0,1x,i0,1x,es24.16)') 'P ', k, j, g%eval([q(j)])
      end do
    end if
    deallocate(fn)
    deallocate(x, y, q)
  end do
  close(10)

  !! antiderivative of a smoothed table must fail cleanly; linear must succeed
  allocate(x(4), y(4))
  x = [0.0_r8, 1.0_r8, 2.0_r8, 4.0_r8]
  y = [1.0_r8, 3.0_r8, 2.0_r8, 2.0_r8]
  if (allocated(fp)) deallocate(fp)
  call alloc_tabular_scalar_func(fp, x, y, smooth=.true.)
  if (allocated(g)) deallocate(g)
  if (allocated(errmsg)) deallocate(errmsg)
  call alloc_scalar_func_antideriv(fp, 0.0_r8, 0.0_r8, g, stat, errmsg)
  if (stat /= 0) then
    if (allocated(errmsg)) then
      if (len_trim(errmsg) > 0) then
        write(*,'(a)') 'ADSMOOTH NONZERO MSG'
      else
        write(*,'(a)') 'ADSMOOTH NONZERO NOMSG'
      end if
    else
      write(*,'(a)') 'ADSMOOTH NONZERO NOMSG'
    end if
  else
    write(*,'(a)') 'ADSMOOTH ZERO'
  end if
  deallocate(fp)
  call alloc_tabular_scalar_func(fp, x, y)
  if (allocated(g)) deallocate(g)
  call alloc_scalar_func_antideriv(fp, 0.0_r8, 0.0_r8, g, stat, errmsg)
  if (stat == 0) then
    write(*,'(a,es24.16)') 'ADLINEAR ', g%eval([3.0_r8])
  else
    write(*,'(a)') 'ADLINEAR FAILED'
  end if
  deallocate(fp)
  call alloc_tabular_scalar_func(fp, x, y, smooth=.false.)
  if (allocated(g)) deallocate(g)
  call alloc_scalar_func_antideriv(fp, 0.0_r8, 0.0_r8, g, stat, errmsg)
  if (stat == 0) then
    write(*,'(a,es24.16)') 'ADLINEAR2 ', g%eval([3.0_r8])
  else
    write(*,'(a)') 'ADLINEAR2 FAILED'
  end if
  write(*,'(a)') 'API_DONE'
end program
EOF

cat > nml_driver.F90 <<'EOF'
program nml_driver
  use kinds, only: r8
  use scalar_func_class
  use function_namelist
  implicit none
  class(scalar_func), allocatable :: f
  character(len=64) :: names(5) = [character(64) :: 'fa', 'fl', 'fd', 'fu', 'fp']
  real(r8) :: q(4) = [0.25_r8, 0.75_r8, 3.25_r8, 2.5_r8]
  integer :: j, k
  open(11, file='input.inp', status='old', action='read')
  call read_function_namelists(11)
  write(*,'(a)') 'READ_DONE'
  do k = 1, size(names)
    call lookup_func(trim(names(k)), f)
    if (.not.allocated(f)) cycle
    do j = 1, size(q)
      write(*,'(a,a,1x,i0,1x,es24.16)') 'N ', trim(names(k)), j, f%eval([q(j)])
    end do
    deallocate(f)
  end do
  write(*,'(a)') 'NML_DONE'
end program
EOF

$FC $FFLAGS -c api_driver.F90 -o api_driver.o > api_build.log 2>&1 || { cat api_build.log | head -30; fail "API driver does not compile (constructor/factory interface with optional SMOOTH argument missing?)"; }
$FC -o api_driver api_driver.o "${OBJS[@]}" $LIBS > api_link.log 2>&1 || { head -30 api_link.log; fail "API driver link failed"; }
$FC $FFLAGS -c nml_driver.F90 -o nml_driver.o > nml_build.log 2>&1 || { head -30 nml_build.log; fail "namelist driver does not compile"; }
$FC -o nml_driver nml_driver.o "${OBJS[@]}" $LIBS > nml_link.log 2>&1 || { head -30 nml_link.log; fail "namelist driver link failed"; }

# ---------------- generate tables + expected values ----------------
cat > gen.py <<'EOF'
import sys, json
tables = [
  ([0,1,2,3,4], [0,1,1,1,2]),
  ([0,1], [1,3]),
  ([0,1,3], [0,2,0]),
  ([0,0.5,1.5,2,3,4.5,5], [1,1,2,4,4,4,3]),
  ([-2,-1,0,1,2,3], [4,1,0,1,4,9]),
  ([0,1,2,3,4,5], [0,0,0,1,1,1]),
  ([1,2,4,8,9], [3,-1,2,2,5]),
  ([0,2,3,4,6,7,8], [0,0,1,3,3,3,0]),
  ([0,1,2,3,4,5], [0,0,0,1,2,3]),
  ([0,1,2,3,4,5], [3,2,1,1,1,1]),
  ([0,1,2,3,4,5], [0,1,2,1,0,-1]),
  ([0,0.5,1,2,3,3.5], [5,5,5,3,1,0]),
]
def tangents(x,y):
    n=len(x)
    if n==2:
        s=(y[1]-y[0])/(x[1]-x[0]); return [s,s]
    d=[(y[i+1]-y[i])/(x[i+1]-x[i]) for i in range(n-1)]
    e=[None,None]+d+[None,None]
    e[1]=2*e[2]-e[3]; e[0]=2*e[1]-e[2]
    e[n+1]=2*e[n]-e[n-1]; e[n+2]=2*e[n+1]-e[n]
    t=[]
    for i in range(n):
        L=e[i+1]; R=e[i+2]
        wl=abs(e[i+3]-e[i+2]); wr=abs(e[i+1]-e[i])
        if wl+wr==0:
            t.append(L if abs(L)<abs(R) else R)
        else:
            t.append((wl*L+wr*R)/(wl+wr))
    return t
def ev(x,y,t,xv,smooth=True):
    n=len(x)
    if xv<=x[0]: return y[0]
    if xv>=x[-1]: return y[-1]
    j=max(i for i in range(n-1) if x[i]<xv)
    h=x[j+1]-x[j]; s=(xv-x[j])/h
    if not smooth:
        return y[j]+(y[j+1]-y[j])*s
    return y[j]*(2*s**3-3*s**2+1)+h*t[j]*(s**3-2*s**2+s)+y[j+1]*(-2*s**3+3*s**2)+h*t[j+1]*(s**3-s**2)
out=[str(len(tables))]
exp={}
for k,(x,y) in enumerate(tables,1):
    x=[float(v) for v in x]; y=[float(v) for v in y]
    q=[x[0]-1.0]+list(x)+[x[-1]+0.5]
    for i in range(len(x)-1):
        for f in (0.1,0.25,0.5,0.7,0.9):
            q.append(x[i]+f*(x[i+1]-x[i]))
    t=tangents(x,y)
    out += [str(len(x)), ' '.join(repr(v) for v in x), ' '.join(repr(v) for v in y), str(len(q)), ' '.join(repr(v) for v in q)]
    for j,qv in enumerate(q,1):
        exp[f"{k} {j}"]=(ev(x,y,t,qv,True), ev(x,y,t,qv,False))
open('tables.txt','w').write('\n'.join(out)+'\n')
json.dump(exp, open('expected.json','w'))
EOF
python3 gen.py || fail "generator failed"

./api_driver > api_out.txt 2>&1
api_rc=$?
cat > check_api.py <<'EOF'
import json, sys
exp=json.load(open('expected.json'))
lines=open('api_out.txt').read().splitlines()
ok=True
def close(a,b): return abs(a-b) <= 1e-10*(1+abs(b))
seenS=set(); seenP=set()
for ln in lines:
    p=ln.split()
    if not p: continue
    if p[0]=='S' and len(p)==7:
        key=f"{p[1]} {p[2]}"; s,l=exp[key]; vals=[float(v) for v in p[3:]]
        seenS.add(key)
        if not close(vals[0],s):
            print(f"smooth mismatch table {p[1]} pt {p[2]}: got {vals[0]} expected {s}"); ok=False
        if not close(vals[1],l):
            print(f"linear (smooth=.false.) mismatch table {p[1]} pt {p[2]}: got {vals[1]} expected {l}"); ok=False
        if not close(vals[2],s):
            print(f"alloc_tabular_scalar_func(dim=2,smooth) mismatch table {p[1]} pt {p[2]}: got {vals[2]} expected {s}"); ok=False
        if not close(vals[3],s):
            print(f"new_tabular_scalar_func(smooth) mismatch table {p[1]} pt {p[2]}: got {vals[3]} expected {s}"); ok=False
    elif p[0]=='P' and len(p)==4:
        key=f"{p[1]} {p[2]}"; s,_=exp[key]; seenP.add(key)
        if not close(float(p[3]),2.5*s):
            print(f"product 2.5*f mismatch table {p[1]} pt {p[2]}: got {p[3]} expected {2.5*s}"); ok=False
    elif p[0]=='PRODSTAT':
        print("product of constant and smoothed tabular function failed"); ok=False
if seenS!=set(exp) or seenP!=set(exp):
    print("missing evaluation output"); ok=False
txt='\n'.join(lines)
if 'ADSMOOTH NONZERO MSG' not in txt:
    print("antiderivative of smoothed tabular function did not return nonzero stat with a message"); ok=False
# linear antiderivative of table x=[0,1,2,4], y=[1,3,2,2] from 0 to 3: 2 + 2.5 + 2 = 6.5
for tag in ('ADLINEAR ','ADLINEAR2 '):
    v=[l for l in lines if l.startswith(tag)]
    if not v or not close(float(v[0].split()[1]),6.5):
        print(f"antiderivative of linear tabular function broken ({tag.strip()})"); ok=False
if 'API_DONE' not in txt:
    print("API driver did not complete"); ok=False
sys.exit(0 if ok else 1)
EOF
if ! python3 check_api.py; then
  echo "--- api driver output (tail) ---"; tail -20 api_out.txt
  fail "API behaviour check failed"
fi
[[ $api_rc -eq 0 ]] || fail "API driver exited with status $api_rc"
echo "verify: API checks OK"

# ---------------- namelist checks ----------------
run_nml() { # $1 = input content file; output in nml_out.txt; returns exit code
  cp "$1" input.inp
  ./nml_driver > nml_out.txt 2>&1
}

cat > in_good.inp <<'EOF'
Header text
&FUNCTION
  name = 'fa'
  type = 'tabular'
  tabular_data = 0.0 0.0  1.0 1.0  2.0 1.0  3.0 1.0  4.0 2.0
  tabular_interp = 'akima'
/
&FUNCTION
  name = 'fl'
  type = 'tabular'
  tabular_data = 0.0 0.0  1.0 1.0  2.0 1.0  3.0 1.0  4.0 2.0
  tabular_interp = 'Linear'
/
&FUNCTION
  name = 'fd'
  type = 'tabular'
  tabular_data = 0.0 0.0  1.0 1.0  2.0 1.0  3.0 1.0  4.0 2.0
/
&FUNCTION
  name = 'fu'
  type = 'tabular'
  tabular_data = 0.0 0.0  1.0 1.0  2.0 1.0  3.0 1.0  4.0 2.0
  tabular_interp = 'AKIMA'
/
EOF
run_nml in_good.inp; rc=$?
[[ $rc -eq 0 ]] || { tail -20 nml_out.txt; fail "valid TABULAR_INTERP input rejected (rc=$rc)"; }
cat > check_nml.py <<'EOF'
import sys
vals={}
for ln in open('nml_out.txt'):
    p=ln.split()
    if len(p)==4 and p[0]=='N': vals[(p[1],int(p[2]))]=float(p[3])
sm=[0.3671875,0.9140625,1.0859375,1.0]
li=[0.25,0.75,1.25,1.0]
exp={'fa':sm,'fu':sm,'fl':li,'fd':li}
ok=True
for n,e in exp.items():
    for j,v in enumerate(e,1):
        g=vals.get((n,j))
        if g is None or abs(g-v)>1e-10:
            print(f"namelist function {n} point {j}: got {g} expected {v}"); ok=False
sys.exit(0 if ok else 1)
EOF
python3 check_nml.py || { tail -20 nml_out.txt; fail "namelist-defined functions evaluate incorrectly"; }

cat > in_bad.inp <<'EOF'
&FUNCTION
  name = 'fa'
  type = 'tabular'
  tabular_data = 0.0 0.0  1.0 1.0  2.0 1.0  3.0 1.0  4.0 2.0
  tabular_interp = 'cubic-spline'
/
EOF
run_nml in_bad.inp; rc=$?
if [[ $rc -eq 0 ]] || grep -q 'NML_DONE' nml_out.txt || grep -q 'READ_DONE' nml_out.txt; then
  tail -20 nml_out.txt; fail "unknown TABULAR_INTERP value was not a fatal error"
fi

cat > in_warn.inp <<'EOF'
&FUNCTION
  name = 'fp'
  type = 'polynomial'
  poly_coefficients = 1.0 2.0
  poly_exponents(1,:) = 0 1
  tabular_interp = 'akima'
/
EOF
run_nml in_warn.inp; rc=$?
[[ $rc -eq 0 ]] || { tail -20 nml_out.txt; fail "TABULAR_INTERP with non-tabular TYPE should only warn (rc=$rc)"; }
grep -i '^VWARN:' nml_out.txt | grep -qi 'tabular_interp' || { tail -20 nml_out.txt; fail "no warning naming TABULAR_INTERP for non-tabular TYPE"; }
grep -q '^N fp 2 ' nml_out.txt || fail "polynomial function not defined"

cat > in_nowarn.inp <<'EOF'
&FUNCTION
  name = 'fp'
  type = 'polynomial'
  poly_coefficients = 1.0 2.0
  poly_exponents(1,:) = 0 1
/
EOF
run_nml in_nowarn.inp; rc=$?
[[ $rc -eq 0 ]] || fail "plain polynomial input failed"
if grep -i '^VWARN:' nml_out.txt | grep -qi 'tabular_interp'; then
  fail "spurious TABULAR_INTERP warning when keyword not given"
fi
echo "verify: namelist checks OK"

echo PASS
