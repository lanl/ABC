#!/bin/bash
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

if [[ ! -d "$SRC/src/truchas" && -d "$SRC/truchas/src/truchas" ]]; then SRC="$SRC/truchas"; fi
[[ -d "$SRC/src/truchas" ]] || fail "no src/truchas under $SRC"
command -v python3 >/dev/null || fail "python3 missing"
command -v gfortran-11 >/dev/null || fail "gfortran-11 missing"

# ---------------------------------------------------------------- structural
cat > "$SCRATCH/structural.py" <<'PYEOF'
import os, re, sys
root = sys.argv[1]
src = os.path.join(root, 'src')
problems = []
util = os.path.join(src, 'truchas', 'utilities')
for rel in ['ArrayAllocate_Module.F90', 'Test/ArrayAllocate_Test.f90',
            'Test/Makefile.ArrayAllocate', 'Test/Output_Module.f90']:
    if os.path.lexists(os.path.join(util, rel)):
        problems.append('file still present: src/truchas/utilities/' + rel)

def strip_comment(line):
    out = []; q = None
    for ch in line:
        if q:
            out.append(ch)
            if ch == q: q = None
        elif ch in "'\"":
            q = ch; out.append(ch)
        elif ch == '!':
            break
        else:
            out.append(ch)
    return ''.join(out)

code_pat = re.compile(r'\b(arrayallocate_module|arraycreate\w*|arraydestroy\w*)\b', re.I)
cm_pat = re.compile(r'arrayallocate', re.I)
for d, ds, fs in os.walk(src):
    ds.sort()
    for f in sorted(fs):
        p = os.path.join(d, f)
        rel = os.path.relpath(p, root)
        if re.search(r'\.(F90|f90|F|f|fpp|FPP|inc)$', f):
            for i, line in enumerate(open(p, errors='replace'), 1):
                if code_pat.search(strip_comment(line)):
                    problems.append('%s:%d still uses the wrapper: %s' % (rel, i, line.strip()))
        elif f == 'CMakeLists.txt' or f.endswith('.cmake'):
            for i, line in enumerate(open(p, errors='replace'), 1):
                if cm_pat.search(line.split('#', 1)[0]):
                    problems.append('%s:%d build list still references ArrayAllocate: %s' % (rel, i, line.strip()))
for p in problems: print('STRUCT:', p)
sys.exit(1 if problems else 0)
PYEOF
python3 "$SCRATCH/structural.py" "$SRC" || fail "structural check failed"
echo "verify: structural check ok"

# ---------------------------------------------------------------- compile
cat > "$SCRATCH/fbuild.py" <<'PYEOF'
import os, re, sys, subprocess, concurrent.futures as cf

root = os.path.abspath(sys.argv[1])
out = os.path.abspath(sys.argv[2])
os.makedirs(out, exist_ok=True)
src = os.path.join(root, 'src')

SKIP_DIRS = {'Test', 'test', 'tests', 'tools', 'testing', 'python', 'doc', 'examples'}
modre = re.compile(r'^\s*module\s+(\w+)\s*(?:!.*)?$', re.I | re.M)
usere = re.compile(r'^\s*use\s*(?:,\s*\w+\s*::)?\s*(\w+)', re.I | re.M)

files = []
for d, ds, fs in os.walk(src):
    ds[:] = sorted(x for x in ds if x not in SKIP_DIRS)
    for f in sorted(fs):
        if re.search(r'\.(F90|f90|F)$', f):
            files.append(os.path.join(d, f))

mods = {}
uses = {}
for p in files:
    t = open(p, errors='replace').read()
    for m in modre.findall(t):
        n = m.lower()
        if n == 'procedure':
            continue
        mods.setdefault(n, []).append(p)
    uses[p] = set(u.lower() for u in usere.findall(t))

def prov(u):
    c = mods.get(u)
    return sorted(c, key=lambda s: (len(s), s))[0] if c else None

targets = [p for p in files if p.startswith(os.path.join(src, 'truchas') + os.sep)]
order, seen, temp = [], set(), set()
def visit(p):
    if p in seen or p in temp:
        return
    temp.add(p)
    for u in sorted(uses.get(p, ())):
        q = prov(u)
        if q and q != p:
            visit(q)
    temp.discard(p)
    seen.add(p)
    order.append(p)
sys.setrecursionlimit(10000)
for t in targets:
    visit(t)

defs = ("-DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DUSE_PGSLIB -DUSE_UBIKSOLVE "
        "-Duse_PGSLib -DUSE_CHACO -DCHAPARRAL_SUPPORT -DENABLE_DYNAMIC_LOADING "
        "-DSUPPORTS_NEWUNIT -DM64 -DLINUX").split()
incs = []
for d, ds, fs in os.walk(src):
    ds[:] = sorted(ds)
    if any(f.endswith(('.fpp', '.h', '.inc')) or f.endswith('_proto.F') for f in fs) or os.path.basename(d) == 'include':
        incs.append('-I' + d)

ICE_FIX = re.compile(r"call\s+(\w+)\s*%\s*set\s*\(\s*'mesh'\s*,\s*any_mesh\(\s*(\w*)\s*\)\s*\)", re.I)
def ice_fix(m):
    lines = ['block', '  type(any_mesh) :: vfy_box']
    if m.group(2):
        lines.append('  vfy_box%%mesh => %s' % m.group(2))
    lines.append("  call %s%%set('mesh', vfy_box)" % m.group(1))
    lines.append('end block')
    return '\n'.join(lines)

def preprocess(i, p):
    base = os.path.splitext(os.path.basename(p))[0]
    pre = os.path.join(out, '%04d_%s.f90' % (i, base))
    r = subprocess.run(['cpp', '-ansi', '-C', '-ffreestanding', '-I' + os.path.dirname(p)] + incs + defs + [p],
                       capture_output=True, text=True, errors='replace')
    txt = '\n'.join(l for l in r.stdout.splitlines() if not l.startswith('#'))
    txt = ICE_FIX.sub(ice_fix, txt)
    open(pre, 'w').write(txt + '\n')
    return (p, pre)

with cf.ThreadPoolExecutor(16) as ex:
    pending = list(ex.map(lambda a: preprocess(*a), enumerate(order)))

def comp(pre):
    return subprocess.run(['gfortran-11', '-c', '-O0', '-ffree-line-length-none', '-fallow-argument-mismatch',
                           '-fallow-invalid-boz', '-w', '-J', out, '-I', out, '-I/opt/truchas-tpl/lib',
                           '-o', pre[:-4] + '.o', pre], capture_output=True, text=True, errors='replace', cwd=out)

errs = {}
while pending:
    nxt = []
    for p, pre in pending:
        c = comp(pre)
        if c.returncode != 0:
            nxt.append((p, pre))
            errs[p] = c.stderr
    if len(nxt) == len(pending):
        break
    pending = nxt

failed = {p for p, _ in pending}
EXTERNAL_ONLY = {'netcdf'}
missing_re = re.compile(r"Cannot open module file .(\w+)\.mod", re.I)
env_excluded = set()
changed = True
while changed:
    changed = False
    for p in failed - env_excluded:
        m = missing_re.search(errs[p])
        if not m:
            continue
        mn = m.group(1).lower()
        q = prov(mn)
        if mn in EXTERNAL_ONLY or (q is not None and q in env_excluded):
            env_excluded.add(p)
            changed = True

genuine = sorted(failed - env_excluded)
for p in sorted(env_excluded):
    print('ENV-EXCLUDED', os.path.relpath(p, root))
for p in genuine:
    print('COMPILE-FAIL', os.path.relpath(p, root))
    print(errs[p][:4000])
print('BUILD-SUMMARY files=%d failed=%d env_excluded=%d genuine=%d' % (len(order), len(failed), len(env_excluded), len(genuine)))
sys.exit(1 if genuine else 0)
PYEOF
python3 "$SCRATCH/fbuild.py" "$SRC" "$SCRATCH/obj" > "$SCRATCH/build.log" 2>&1
brc=$?
grep -v '^ENV-EXCLUDED' "$SCRATCH/build.log" | tail -n 200
[[ $brc -eq 0 ]] || fail "Fortran sources do not compile"
for m in var_vector_module var_vector_types discrete_op_module projection_module projection_data_module \
         turbulence_module bc_set_module property_module preconditioners; do
  [[ -f "$SCRATCH/obj/$m.mod" ]] || fail "module $m was not compiled"
done
echo "verify: compile check ok"

# ---------------------------------------------------------------- runtime checks
RT="$SCRATCH/rt"; mkdir -p "$RT"
cat > "$RT/drv.f90" <<'F90EOF'
program vv_check
  use kinds, only: r8
  use var_vector_module
  implicit none
  integer, parameter :: n = 5
  integer :: sz(n) = [3, 0, 5, 1, 2]
  type(real_var_vector), allocatable :: rv(:)
  type(int_var_vector),  allocatable :: iv(:)
  type(log_var_vector),  allocatable :: lv(:)
  type(real_var_vector), allocatable :: rz(:)
  real(r8), pointer :: rflat(:)
  integer, pointer :: iflat(:)
  logical, pointer :: lflat(:)
  integer :: i, j, k, iter, tot
  integer :: nerr
  nerr = 0
  tot = sum(sz)
  do iter = 1, 50
    allocate(rv(n), iv(n), lv(n))
    call create(rv, sz)
    call create(iv, sz)
    call create(lv, sz)
    if (any(sizes(rv) /= sz)) call bad('real sizes')
    if (any(sizes(iv) /= sz)) call bad('int sizes')
    if (any(sizes(lv) /= sz)) call bad('log sizes')
    k = 0
    do i = 1, n
      if (rv(i)%L /= sz(i) .or. iv(i)%L /= sz(i) .or. lv(i)%L /= sz(i)) call bad('L field')
      if (.not.associated(rv(i)%v) .or. .not.associated(iv(i)%v) .or. .not.associated(lv(i)%v)) call bad('v assoc')
      if (size(rv(i)%v) /= sz(i) .or. size(iv(i)%v) /= sz(i) .or. size(lv(i)%v) /= sz(i)) call bad('v size')
      do j = 1, sz(i)
        k = k + 1
        rv(i)%v(j) = 1.5_r8 * k + iter
        iv(i)%v(j) = 7 * k + iter
        lv(i)%v(j) = mod(k + iter, 3) == 0
      end do
    end do
    rflat => flatten(rv)
    iflat => flatten(iv)
    lflat => flatten(lv)
    if (size(rflat) /= tot .or. size(iflat) /= tot .or. size(lflat) /= tot) call bad('flatten size')
    do k = 1, tot
      if (rflat(k) /= 1.5_r8 * k + iter) call bad('real flatten value')
      if (iflat(k) /= 7 * k + iter) call bad('int flatten value')
      if (lflat(k) .neqv. (mod(k + iter, 3) == 0)) call bad('log flatten value')
    end do
    rflat(1) = -99.0_r8
    if (rv(1)%v(1) /= -99.0_r8) call bad('flatten not aliased to storage')
    call destroy(rv)
    call destroy(iv)
    call destroy(lv)
    do i = 1, n
      if (associated(rv(i)%v) .or. associated(iv(i)%v) .or. associated(lv(i)%v)) call bad('v not nullified')
      if (rv(i)%L /= -1 .or. iv(i)%L /= -1 .or. lv(i)%L /= -1) call bad('L not reset')
    end do
    if (associated(rv(1)%container) .or. associated(iv(1)%container) .or. associated(lv(1)%container)) &
        call bad('container not nullified')
    deallocate(rv, iv, lv)
  end do
  allocate(rz(0))
  call create(rz, [integer::])
  call destroy(rz)
  deallocate(rz)
  if (nerr /= 0) error stop 1
  print *, 'VV-RUNTIME-OK'
contains
  subroutine bad(msg)
    character(*) :: msg
    print *, 'VV-RUNTIME-FAIL: ', msg
    nerr = nerr + 1
    if (nerr > 20) error stop 1
  end subroutine
end program
F90EOF
cat > "$RT/turb.f90" <<'F90EOF'
program turb_check
  use kinds, only: r8
  use turbulence_module, only: turbulence_model, turbulence_allocate, Nu_Turb
  use legacy_mesh_api, only: ncells
  implicit none
  interface
    subroutine vfy_set_ncells(n) bind(c, name='vfy_set_ncells')
      use iso_c_binding, only: c_int
      integer(c_int), value :: n
    end subroutine
  end interface
  call vfy_set_ncells(37)
  if (ncells /= 37) error stop 2
  turbulence_model = 'alg'
  call turbulence_allocate
  if (size(Nu_Turb) /= 37) then
    print *, 'TURB-FAIL: Nu_Turb size', size(Nu_Turb)
    error stop 1
  end if
  if (any(Nu_Turb /= 0.0_r8)) then
    print *, 'TURB-FAIL: Nu_Turb not zeroed'
    error stop 1
  end if
  Nu_Turb = 1.0_r8
  if (sum(Nu_Turb) /= 37.0_r8) error stop 1
  print *, 'TURB-RUNTIME-OK'
end program
F90EOF
cat > "$RT/setn.c" <<'CEOF'
extern int __common_impl_MOD_ncells;
void vfy_set_ncells(int n) { __common_impl_MOD_ncells = n; }
CEOF
(
  cd "$RT" || exit 1
  ar qc lib.a "$SCRATCH"/obj/*.o || exit 1
  gfortran-11 -c -I "$SCRATCH/obj" drv.f90 -o drv.o || exit 1
  gfortran-11 -o vv drv.o lib.a -Wl,--unresolved-symbols=ignore-all || exit 1
  gfortran-11 -c -I "$SCRATCH/obj" turb.f90 -o turb.o || exit 1
  gcc-11 -c setn.c -o setn.o || exit 1
  gfortran-11 -o tt turb.o setn.o lib.a -Wl,--unresolved-symbols=ignore-all || exit 1
) > "$RT/link.log" 2>&1 || { grep -v -i warning "$RT/link.log" | tail -n 50; fail "could not link runtime drivers"; }

if command -v valgrind >/dev/null; then
  out="$(cd "$RT" && valgrind -q --leak-check=full --errors-for-leak-kinds=definite --error-exitcode=9 ./vv 2>&1)"; rrc=$?
else
  out="$(cd "$RT" && ./vv 2>&1)"; rrc=$?
fi
echo "$out" | tail -n 40
[[ $rrc -eq 0 ]] || fail "var_vector runtime check failed (rc=$rrc)"
echo "$out" | grep -q 'VV-RUNTIME-OK' || fail "var_vector runtime check did not complete"
echo "verify: var_vector runtime check ok"

out="$(cd "$RT" && ./tt 2>&1)"; rrc=$?
echo "$out" | tail -n 20
[[ $rrc -eq 0 ]] || fail "turbulence_allocate runtime check failed (rc=$rrc)"
echo "$out" | grep -q 'TURB-RUNTIME-OK' || fail "turbulence runtime check did not complete"
echo "verify: turbulence runtime check ok"

echo PASS
exit 0
