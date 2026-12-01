#!/bin/bash
# Hidden verifier: Kuprat grid-to-grid mapper with degenerate-hex (tet/pyramid/prism) meshes.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -d "$SRC/truchas/src/truchas/data_mapping" && ! -d "$SRC/src/truchas/data_mapping" ]]; then
  SRC="$SRC/truchas"
fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "$*"; echo FAIL; exit 1; }

KDIR="$SRC/src/truchas/data_mapping/kuprat"
[[ -f "$KDIR/grid_mapping_module.F90" ]] || fail "grid_mapping_module.F90 not found under $SRC"

FC=""
for c in gfortran-11 gfortran; do
  if command -v "$c" >/dev/null 2>&1; then FC="$c"; break; fi
done
[[ -n "$FC" ]] || fail "no Fortran compiler"

cat > "$SCRATCH/driver.F90" <<'DRIVER_EOF'
program mixed_map_test
  use grid_mapping_module
  implicit none
  integer, parameter :: dp = kind(1.0d0)
  integer :: nfail = 0
  integer(8) :: seed = 12345_8
  type(gm_mesh) :: amix, atet8, btet4, bhex3, bhex5, atet8b, atet8c

  call build_mixed(4, amix)
  call relabel(amix)
  call build_kuhn(3, atet8, .true.)
  call relabel(atet8)
  call build_kuhn(2, atet8b, .true.)
  call relabel(atet8b)
  call build_kuhn(4, atet8c, .true.)
  call build_kuhn(3, btet4, .false.)
  call build_hex(3, bhex3)
  call build_hex(5, bhex5)

  call check_pair('mixed->hex3', amix, bhex3)
  call check_pair('mixed->hex5', amix, bhex5)
  call check_pair('tet8->hex5', atet8, bhex5)
  call check_pair('mixed->tet4', amix, btet4)
  call check_pair('tet8->tet4', atet8, btet4)
  call check_pair('tet8b->hex3', atet8b, bhex3)
  call check_pair('tet8c->hex5', atet8c, bhex5)
  call check_pair('tet4->hex3', btet4, bhex3)
  call check_pair('hex3->hex5', bhex3, bhex5)

  if (nfail == 0) then
    print '(a)', 'DRIVER_RESULT OK'
  else
    print '(a,i0)', 'DRIVER_RESULT BAD ', nfail
  end if

contains

  subroutine relabel(m)
    type(gm_mesh), intent(inout) :: m
    integer :: perm(m%nnod), r, s, tmp
    real(dp) :: x(3,m%nnod)
    perm = [(r, r=1,m%nnod)]
    do r = m%nnod, 2, -1
      s = rnd(r) + 1
      tmp = perm(r); perm(r) = perm(s); perm(s) = tmp
    end do
    x = m%pos_node
    m%pos_node(:,perm) = x
    do r = 1, m%nelt
      m%node_elt(:,r) = perm(m%node_elt(:,r))
    end do
  end subroutine

  integer function rnd(n)
    integer, intent(in) :: n
    seed = mod(seed*1103515245_8 + 12345_8, 2147483648_8)
    rnd = int(mod(seed/65536_8, int(n,8)))
  end function

  real(dp) function tetvol(x1,x2,x3,x4)
    real(dp), intent(in) :: x1(3),x2(3),x3(3),x4(3)
    real(dp) :: a(3),b(3),c(3)
    a = x2-x1; b = x3-x1; c = x4-x1
    tetvol = (c(1)*(a(2)*b(3)-a(3)*b(2)) + c(2)*(a(3)*b(1)-a(1)*b(3)) + c(3)*(a(1)*b(2)-a(2)*b(1)))/6
  end function

  integer function nid(i,j,k,n)
    integer, intent(in) :: i,j,k,n
    nid = 1 + i + (n+1)*(j + (n+1)*k)
  end function

  subroutine grid_nodes(n, m, extra)
    integer, intent(in) :: n, extra
    type(gm_mesh), intent(inout) :: m
    integer :: i,j,k
    m%nnod = (n+1)**3 + extra
    allocate(m%pos_node(3,m%nnod))
    do k = 0, n; do j = 0, n; do i = 0, n
      m%pos_node(:,nid(i,j,k,n)) = [real(i,dp),real(j,dp),real(k,dp)]/n
    end do; end do; end do
  end subroutine

  subroutine cube_nodes(i,j,k,n,c)
    integer, intent(in) :: i,j,k,n
    integer, intent(out) :: c(8)
    c(1)=nid(i,j,k,n); c(2)=nid(i+1,j,k,n); c(3)=nid(i+1,j+1,k,n); c(4)=nid(i,j+1,k,n)
    c(5)=nid(i,j,k+1,n); c(6)=nid(i+1,j,k+1,n); c(7)=nid(i+1,j+1,k+1,n); c(8)=nid(i,j+1,k+1,n)
  end subroutine

  subroutine build_hex(n, m)
    integer, intent(in) :: n
    type(gm_mesh), intent(out) :: m
    integer :: i,j,k,e,c(8)
    call grid_nodes(n, m, 0)
    m%nelt = n**3
    allocate(m%node_elt(8,m%nelt), m%block_elt(m%nelt))
    m%block_elt = 1
    e = 0
    do k = 0, n-1; do j = 0, n-1; do i = 0, n-1
      call cube_nodes(i,j,k,n,c)
      e = e + 1
      m%node_elt(:,e) = c
    end do; end do; end do
  end subroutine

  subroutine add_tet(m, e, t, deg)
    type(gm_mesh), intent(inout) :: m
    integer, intent(inout) :: e
    integer, intent(in) :: t(4)
    logical, intent(in) :: deg
    integer :: p(4), q(4), r, s, tmp
    q = t
    do r = 4, 2, -1
      s = rnd(r) + 1
      tmp = q(r); q(r) = q(s); q(s) = tmp
    end do
    if (tetvol(m%pos_node(:,q(1)),m%pos_node(:,q(2)),m%pos_node(:,q(3)),m%pos_node(:,q(4))) < 0) then
      tmp = q(3); q(3) = q(4); q(4) = tmp
    end if
    p = q
    e = e + 1
    if (deg) then
      m%node_elt(:,e) = p([1,1,2,3,4,4,4,4])
    else
      m%node_elt(:,e) = p
    end if
  end subroutine

  subroutine build_kuhn(n, m, deg)
    integer, intent(in) :: n
    type(gm_mesh), intent(out) :: m
    logical, intent(in) :: deg
    integer :: i,j,k,e,ip,v(3),t(4)
    integer, parameter :: perms(3,6) = reshape([1,2,3, 1,3,2, 2,1,3, 2,3,1, 3,1,2, 3,2,1],[3,6])
    call grid_nodes(n, m, 0)
    m%nelt = 6*n**3
    allocate(m%node_elt(merge(8,4,deg),m%nelt), m%block_elt(m%nelt))
    m%block_elt = 1
    e = 0
    do k = 0, n-1; do j = 0, n-1; do i = 0, n-1
      do ip = 1, 6
        v = [i,j,k]
        t(1) = nid(v(1),v(2),v(3),n)
        v(perms(1,ip)) = v(perms(1,ip)) + 1
        t(2) = nid(v(1),v(2),v(3),n)
        v(perms(2,ip)) = v(perms(2,ip)) + 1
        t(3) = nid(v(1),v(2),v(3),n)
        t(4) = nid(i+1,j+1,k+1,n)
        call add_tet(m, e, t, deg)
      end do
    end do; end do; end do
  end subroutine

  subroutine build_mixed(n, m)
    integer, intent(in) :: n
    type(gm_mesh), intent(out) :: m
    integer, parameter :: hf(4,6) = reshape([3,7,8,4, 5,6,2,1, 1,4,8,5, 6,7,3,2, 1,2,3,4, 6,5,8,7],[4,6])
    integer :: i,j,k,e,c(8),f,r,b(4),ncen,cen,tri(3,2),pr(6),it
    ncen = 0
    do k = 0, n-1; do j = 0, n-1; do i = 0, n-1
      if (i /= 1 .and. mod(i+j+k,2) == 1) ncen = ncen + 1
    end do; end do; end do
    call grid_nodes(n, m, ncen)
    allocate(m%node_elt(8,6*n**3), m%block_elt(6*n**3))
    e = 0
    cen = (n+1)**3
    do k = 0, n-1; do j = 0, n-1; do i = 0, n-1
      call cube_nodes(i,j,k,n,c)
      if (i == 1) then
        ! prism column: split by diagonal in xy plane
        if (mod(j,2) == 0) then
          tri(:,1) = [1,2,3]; tri(:,2) = [1,3,4]
        else
          tri(:,1) = [1,2,4]; tri(:,2) = [2,3,4]
        end if
        do it = 1, 2
          r = rnd(3)
          b(1:3) = cshift(tri(:,it), r)
          pr(1:3) = c(b(1:3)); pr(4:6) = c(b(1:3)+4)
          e = e + 1
          m%node_elt(:,e) = pr([1,4,5,2,3,6,6,3])
        end do
      else if (mod(i+j+k,2) == 0) then
        r = rnd(4)
        e = e + 1
        m%node_elt(1:4,e) = cshift(c(1:4), r)
        m%node_elt(5:8,e) = cshift(c(5:8), r)
      else
        cen = cen + 1
        m%pos_node(:,cen) = ([real(i,dp),real(j,dp),real(k,dp)] + 0.5_dp)/n
        do f = 1, 6
          r = rnd(4)
          b = cshift(c(hf(:,f)), r)
          e = e + 1
          m%node_elt(:,e) = [b(1),b(2),b(3),b(4),cen,cen,cen,cen]
        end do
      end if
    end do; end do; end do
    m%nelt = e
    m%node_elt = m%node_elt(:,1:e)
    m%block_elt = 1
    m%block_elt = m%block_elt(1:e)
  end subroutine

  real(dp) function exact_vol(m, e)
    type(gm_mesh), intent(in) :: m
    integer, intent(in) :: e
    integer :: q(8)
    real(dp) :: x(3,8), cen(3)
    integer :: f, l
    integer, parameter :: hf(4,6) = reshape([3,7,8,4, 5,6,2,1, 1,4,8,5, 6,7,3,2, 1,2,3,4, 6,5,8,7],[4,6])
    if (size(m%node_elt,1) == 4) then
      q(1:4) = m%node_elt(:,e)
      exact_vol = tetvol(m%pos_node(:,q(1)),m%pos_node(:,q(2)),m%pos_node(:,q(3)),m%pos_node(:,q(4)))
      return
    end if
    q = m%node_elt(:,e)
    x = m%pos_node(:,q)
    cen = sum(x,dim=2)/8
    exact_vol = 0
    ! planar faces only: decompose each face (fan from its first node) into tets with interior point
    do f = 1, 6
      do l = 2, 3
        exact_vol = exact_vol - tetvol(cen, x(:,hf(1,f)), x(:,hf(l,f)), x(:,hf(l+1,f)))
      end do
    end do
  end function

  subroutine fail(label, what, val)
    character(*), intent(in) :: label, what
    real(dp), intent(in) :: val
    nfail = nfail + 1
    print '(4a,es12.4)', 'FAILED ', label, ': ', what, val
  end subroutine

  subroutine check_pair(label, ma, mb)
    character(*), intent(in) :: label
    type(gm_mesh), intent(in) :: ma, mb
    type(grid_int_vols) :: iv
    real(dp), allocatable :: vola(:), volb(:), exa(:), exb(:), vfa(:), vfb(:), fa(:), fb(:), ga(:), xc(:)
    integer :: ier, e
    real(dp), parameter :: tol = 1.0d-8
    real(dp) :: err

    print '(2a)', 'CASE ', label
    ier = 0
    call compute_int_volumes(ma, mb, iv, maxwarn=1000000, ier=ier)
    if (ier /= 0) then
      call fail(label, 'compute_int_volumes ier', real(ier,dp)); return
    end if
    allocate(vola(ma%nelt), volb(mb%nelt), exa(ma%nelt), exb(mb%nelt), vfa(ma%nelt), vfb(mb%nelt))
    call grid_vols(iv, vola, volb, ier)
    if (ier /= 0) then
      call fail(label, 'grid_vols ier', real(ier,dp)); return
    end if
    do e = 1, ma%nelt
      exa(e) = exact_vol(ma, e)
    end do
    do e = 1, mb%nelt
      exb(e) = exact_vol(mb, e)
    end do
    err = maxval(abs(vola-exa)/exa)
    if (err > tol) call fail(label, 'cell volume A rel err', err)
    err = maxval(abs(volb-exb)/exb)
    if (err > tol) call fail(label, 'cell volume B rel err', err)

    call grid_vol_fracs(iv, vfa, vfb, strict=.false., ier=ier)
    if (ier /= 0) then
      call fail(label, 'grid_vol_fracs ier', real(ier,dp)); return
    end if
    err = maxval(abs(vfa-1))
    if (err > 1.0d-6) call fail(label, 'vol frac A max err', err)
    err = maxval(abs(vfb-1))
    if (err > 1.0d-6) call fail(label, 'vol frac B max err', err)

    ! constant field
    allocate(fa(ma%nelt), fb(mb%nelt), ga(ma%nelt))
    fa = 3.5_dp
    call map_cell_field(fa, fb, iv, preserve_constants=.true., strict=.false., defval=-1.0d3, ier=ier)
    err = maxval(abs(fb-3.5_dp))
    if (err > 1.0d-6) call fail(label, 'constant field A->B err', err)
    call map_cell_field(fb, ga, iv, reverse_order=.true., preserve_constants=.true., strict=.false., defval=-1.0d3, ier=ier)
    err = maxval(abs(ga-3.5_dp))
    if (err > 1.0d-6) call fail(label, 'constant field B->A err', err)

    ! conservation of a nonuniform field
    do e = 1, ma%nelt
      fa(e) = 1.0_dp + 2.0_dp*sum(ma%pos_node(:,ma%node_elt(:,e)))/size(ma%node_elt,1) + mod(e,7)
    end do
    call map_cell_field(fa, fb, iv, exactly_conservative=.true., strict=.false., defval=-1.0d3, ier=ier)
    err = abs(sum(fb*exb) - sum(fa*exa))/abs(sum(fa*exa))
    if (err > 1.0d-8) call fail(label, 'conservation A->B rel err', err)
    call map_cell_field(fa, fb, iv, strict=.false., defval=-1.0d3, ier=ier)
    err = abs(sum(fb*exb) - sum(fa*exa))/abs(sum(fa*exa))
    if (err > 1.0d-6) call fail(label, 'integral A->B rel err', err)
    if (minval(fb) < minval(fa)-1.0d-8 .or. maxval(fb) > maxval(fa)+1.0d-8) &
        call fail(label, 'mapped field out of bounds', maxval(fb))
  end subroutine

end program
DRIVER_EOF

cat > "$SCRATCH/f90_assert_stub.F90" <<'STUB_EOF'
subroutine f90_assert(file, line)
  character(*), intent(in) :: file
  integer, intent(in) :: line
  print '(a,a,i0)', 'ASSERTION FAILED: ', file, line
  stop 3
end subroutine
STUB_EOF

# Resolve the Fortran module dependency closure of the Kuprat mapper sources
# within the Truchas source tree and emit a compile order.
python3 - "$SRC" "$KDIR" > "$SCRATCH/order.txt" <<'PY_EOF' || fail "dependency resolution failed"
import os, re, sys
src, kdir = sys.argv[1], sys.argv[2]
root = os.path.join(src, 'src')
modre = re.compile(r'^\s*module\s+(\w+)\s*(!.*)?$', re.I | re.M)
usere = re.compile(r'^\s*use\s*(?:,\s*(intrinsic|non_intrinsic)\s*)?(?:::)?\s*(\w+)', re.I | re.M)
defs = {}
for d, _, fs in os.walk(root):
    if '/Test' in d or '/test' in d or '/self-contained' in d:
        continue
    for f in fs:
        if f.endswith(('.F90', '.f90')):
            p = os.path.join(d, f)
            try:
                t = open(p, errors='replace').read()
            except Exception:
                continue
            for m in modre.finditer(t):
                n = m.group(1).lower()
                if n == 'procedure':
                    continue
                pri = 2 if p.startswith(kdir) else (1 if p.startswith(os.path.join(root, 'truchas')) else 0)
                if n not in defs or pri > defs[n][1]:
                    defs[n] = (p, pri)
seeds = [os.path.join(kdir, f) for f in sorted(os.listdir(kdir)) if f.endswith(('.F90', '.f90'))]
order, state = [], {}
def visit(p, stack=()):
    if state.get(p) == 2:
        return
    if state.get(p) == 1:
        return
    state[p] = 1
    t = open(p, errors='replace').read()
    for m in usere.finditer(t):
        if m.group(1) and m.group(1).lower() == 'intrinsic':
            continue
        n = m.group(2).lower()
        q = defs.get(n, (None,))[0]
        if q and q != p:
            visit(q)
    state[p] = 2
    order.append(p)
for s in seeds:
    visit(s)
print('\n'.join(order))
PY_EOF

INCS=()
while IFS= read -r d; do INCS+=("-I$d"); done < <(find "$SRC/src" -name '*.fpp' -printf '%h\n' 2>/dev/null | sort -u)
INCS=("-I$SRC/src/truchas/utilities" "${INCS[@]}")

mkdir -p "$SCRATCH/obj"
cd "$SCRATCH/obj"
FFLAGS=(-O1 -cpp -ffree-line-length-none -fno-range-check)
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  "$FC" "${FFLAGS[@]}" "${INCS[@]}" -c "$f" > "$SCRATCH/compile.log" 2>&1 || { cat "$SCRATCH/compile.log"; fail "compilation failed: $f"; }
done < "$SCRATCH/order.txt"
"$FC" "${FFLAGS[@]}" -c "$SCRATCH/f90_assert_stub.F90" >/dev/null 2>&1 || fail "stub compile failed"
"$FC" "${FFLAGS[@]}" -c "$SCRATCH/driver.F90" > "$SCRATCH/compile.log" 2>&1 || { cat "$SCRATCH/compile.log"; fail "driver compile failed (public interface of grid_mapping_module changed?)"; }
"$FC" "${FFLAGS[@]}" -o drv ./*.o > "$SCRATCH/link.log" 2>&1 || { cat "$SCRATCH/link.log"; fail "link failed"; }

timeout 600 ./drv > "$SCRATCH/run.log" 2>&1
rc=$?
grep -v '^ *$' "$SCRATCH/run.log" | grep -v 'GET_VOLS_AROUND_ELTA fails\|Warning from routine' | tail -n 80
[[ $rc -eq 0 ]] || fail "driver exited with status $rc"
grep -q '^DRIVER_RESULT OK' "$SCRATCH/run.log" || fail "mapping checks failed"

echo PASS
exit 0
