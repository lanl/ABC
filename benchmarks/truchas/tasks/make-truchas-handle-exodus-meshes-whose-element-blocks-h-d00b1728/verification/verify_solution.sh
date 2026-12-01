#!/bin/bash
# Hidden verifier: Exodus element-block ID reduction (EXODUS_BLOCK_MODULUS) and
# coalescing of duplicate block IDs into single cell sets.
set -uo pipefail

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
[[ -d "$SRC/src/truchas" ]] || fail "no Truchas source tree at $SRC"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
TPL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
FC=gfortran-11
CC=gcc-11
command -v $FC >/dev/null || FC=gfortran
command -v $CC >/dev/null || CC=gcc
NCGEN="$TPL/bin/ncgen"; NCDUMP="$TPL/bin/ncdump"
command -v "$NCGEN" >/dev/null || NCGEN=ncgen
command -v "$NCDUMP" >/dev/null || NCDUMP=ncdump

cd "$SCRATCH"
mkdir -p tools pp tpp mod obj run

# ---------------------------------------------------------------- tools
cat > tools/deps.py <<'PYEOF'
import re, os, sys
root = sys.argv[1]
mods = {}; uses = {}
for dp, dn, fn in os.walk(root):
    dn.sort()
    for f in sorted(fn):
        if not re.search(r'\.(F90|f90)$', f): continue
        p = os.path.join(dp, f)
        if '/Test/' in p or '/test/' in p or '/testing/' in p or '/packages/' in p: continue
        t = open(p, errors='ignore').read()
        for m in re.findall(r'^\s*module\s+(\w+)\s*(?:!.*)?$', t, re.M | re.I):
            if m.lower() != 'procedure': mods.setdefault(m.lower(), p)
        uses[p] = set(u.lower() for u in re.findall(r'^\s*use\s*(?:,\s*\w+\s*::)?\s*(\w+)', t, re.M | re.I))
seen = set(); stack = [os.path.join(root, s) for s in sys.argv[2:]]
while stack:
    p = stack.pop()
    if p in seen: continue
    seen.add(p)
    for u in uses.get(p, ()):
        if u in mods: stack.append(mods[u])
for s in sorted(seen): print(os.path.relpath(s, root))
PYEOF

cat > tools/order.py <<'PYEOF'
import re, sys
files = sys.argv[1:]
mods = {}; uses = {}
for p in files:
    t = open(p, errors='ignore').read()
    for m in re.findall(r'^\s*module\s+(\w+)\s*(?:!.*)?$', t, re.M | re.I):
        if m.lower() != 'procedure': mods[m.lower()] = p
    uses[p] = set(u.lower() for u in re.findall(r'^\s*use\s*(?:,\s*\w+\s*::)?\s*(\w+)', t, re.M | re.I))
out = []; state = {}
def visit(p):
    if state.get(p): return
    state[p] = 1
    for u in sorted(uses[p]):
        if u in mods and mods[u] != p: visit(mods[u])
    out.append(p)
for p in files: visit(p)
print("\n".join(out))
PYEOF

FFLAGS="-c -O0 -ffree-line-length-none -fallow-argument-mismatch -w -Jmod -Imod -I$TPL/lib -I$TPL/include"

# ---------------------------------------------------------------- PGSLib (serial)
PG="$SRC/src/packages/pgslib/src"
[[ -d "$PG/interface" ]] || fail "PGSLib sources not found"
mkdir -p pgsrc
cp -r "$PG/interface" "$PG/serial-src" pgsrc/
find pgsrc \( -name '*.F' -o -name '*.fpp' \) -print0 | xargs -0 sed -i 's|//|@CAT@|g'
for f in $(cd pgsrc && ls interface/*/*.F serial-src/*/*.F); do
  d=$(dirname "$f"); b=$(basename "$f" .F)
  cpp -ansi -P -DGNU_COMPILER -Ipgsrc/$d pgsrc/$f 2>/dev/null | grep -v '^#' | grep -v '!!CPP!!' | sed 's|@CAT@|//|g' > pp/$b.f90
done
cp "$PG/interface/pgslib_c_binding.f90" pp/
for f in $(python3 tools/order.py pp/*.f90); do
  $FC $FFLAGS "$f" -o obj/pgs_$(basename "$f" .f90).o > build.log 2>&1 || { cat build.log >&2; fail "PGSLib compile failed: $f"; }
done
$CC -c -DLINUX "$PG/interface/utility/get_process_info.c" -o obj/c_gpi.o 2>/dev/null || fail "C compile failed"

# ---------------------------------------------------------------- Truchas modules
cd "$SRC/src"
FILES=$(python3 "$SCRATCH/tools/deps.py" . truchas/distributed_mesh/mesh_manager.F90 truchas/input/mesh_input_module.F90) || fail "dependency scan failed"
[[ -f truchas/utilities/f90_assert.F90 ]] && FILES="$FILES truchas/utilities/f90_assert.F90"
cd "$SCRATCH"
mkdir -p tsrc
for f in $FILES; do
  mkdir -p "tsrc/$(dirname "$f")"; cp "$SRC/src/$f" "tsrc/$f"
  cp "$SRC/src/$(dirname "$f")"/*.fpp "tsrc/$(dirname "$f")/" 2>/dev/null || true
done
mkdir -p tsrc/truchas/utilities tsrc/truchas/distributed_mesh
cp "$SRC"/src/truchas/utilities/*.fpp tsrc/truchas/utilities/ 2>/dev/null || true
cp "$SRC"/src/truchas/distributed_mesh/*.fpp tsrc/truchas/distributed_mesh/ 2>/dev/null || true
find tsrc \( -name '*.F90' -o -name '*.fpp' \) -print0 | xargs -0 sed -i 's|//|@CAT@|g'
for f in $FILES; do
  b=$(basename "$f" .F90)
  cpp -ansi -P -DNDEBUG -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DUSE_PGSLIB -DSUPPORTS_NEWUNIT \
      -DM64 -DLINUX -Itsrc/truchas/distributed_mesh -Itsrc/truchas/utilities -Itsrc/$(dirname "$f") \
      "tsrc/$f" 2>/dev/null | sed 's|@CAT@|//|g' > tpp/$b.f90
done
# work around a gfortran-11 ICE on structure constructors with a polymorphic pointer component
sed -i -E "s/call (\w+)%set *\( *'mesh' *, *any_mesh\( *(\w+) *\) *\)/block; type(any_mesh) :: am_tmp__; am_tmp__%mesh => \2; call \1%set ('mesh', am_tmp__); end block/" tpp/mesh_manager.f90
for f in $(python3 tools/order.py tpp/*.f90); do
  $FC $FFLAGS "$f" -o obj/t_$(basename "$f" .f90).o > build.log 2>&1 || { cat build.log >&2; fail "compile failed: $f"; }
done
printf '#define TR_ROUTINE_GLOBAL(name,NAME) name##_\n#define TR_ROUTINE_GLOBAL_(name,NAME) name##_\n' > FortranCInterface_names.h
$CC -c -I. -include stdlib.h "$SRC/src/truchas/utilities/make_directory.c" -o obj/c_md.o 2>/dev/null || fail "C compile failed"
echo 'int interface(void){return 1;}' > chaco_stub.c
$CC -c chaco_stub.c -o obj/c_chaco.o

# ---------------------------------------------------------------- driver
cat > driver.f90 <<'F90EOF'
program block_id_driver
  use parallel_info_module, only: p_info
  use pgslib_module, only: PGSLib_INQUIRE_IO_ROOT_PE, PGSLib_INQUIRE_THISPE_ACTUAL, &
      PGSLib_INQUIRE_NPE, PGSLib_INQUIRE_IO_P, PGSLib_USEGLOBALSERVICES, PGSLib_INITIALIZE
  use parallel_communication, only: init_parallel_communication
  use truchas_env, only: prefix, input_dir
  use truchas_logging_services
  use parameter_list_type
  implicit none
  character(1024) :: mode, arg1, arg2
  integer :: nargs
  p_info%GlobalServicesFlag = PGSLib_USEGLOBALSERVICES()
  call PGSLib_INITIALIZE (0)
  p_info%nPE = PGSLib_INQUIRE_NPE()
  p_info%thisPE = PGSLib_INQUIRE_THISPE_ACTUAL()
  p_info%IO_ROOT_PE = PGSLib_INQUIRE_IO_ROOT_PE()
  p_info%UseGlobalServices = .false.
  p_info%IOP = PGSLib_INQUIRE_IO_P()
  p_info%IsParallel = .true.
  call init_parallel_communication ()
  nargs = command_argument_count()
  call get_command_argument (1, mode)
  call get_command_argument (2, arg1)
  arg2 = ''
  if (nargs >= 3) call get_command_argument (3, arg2)
  prefix = 'drv'
  input_dir = './'
  call TLS_initialize
  select case (trim(mode))
  case ('nml')
    call run_nml (trim(arg1))
  case ('plist')
    call run_plist (trim(arg1), trim(arg2))
  case default
    stop 2
  end select
  print '(a)', 'DRIVER_DONE'
contains
  subroutine run_nml (file)
    use mesh_input_module, only: mesh_input, mesh_read
    use mesh_module, only: MESH_CONNECTIVITY, VERTEX_DATA
    use parameter_module, only: ncells_tot, nnodes_tot
    use mesh_manager, only: peek_truchas_mesh_namelists, enable_mesh, init_mesh_manager
    character(*), intent(in) :: file
    integer :: lun, j, k, n
    logical :: exists
    type(MESH_CONNECTIVITY), allocatable :: mesh(:)
    type(VERTEX_DATA), allocatable :: vertex(:)
    integer, allocatable :: ids(:)
    open(newunit=lun, file=file, status='old', action='read')
    call mesh_input (lun)
    close(lun)
    print '(a)', 'MESH_INPUT_OK'
    allocate(mesh(ncells_tot), vertex(nnodes_tot))
    call mesh_read (mesh, vertex)
    print '(a,i0)', 'LEGACY_NCELL ', size(mesh)
    ids = mesh%CBlockID
    do j = 1, size(ids)
      if (ids(j) == -huge(1)) cycle
      n = count(ids == ids(j))
      print '(a,i0,1x,i0)', 'LEGACY_BLOCK ', ids(j), n
      do k = j+1, size(ids)
        if (ids(k) == ids(j)) ids(k) = -huge(1)
      end do
      ids(j) = -huge(1)
    end do
    call peek_truchas_mesh_namelists
    call enable_mesh ('MAIN', exists)
    if (.not.exists) stop 3
    call init_mesh_manager
    call report_mesh ('MAIN')
  end subroutine run_nml
  subroutine run_plist (file, modstr)
    use mesh_manager, only: init_mesh_manager
    character(*), intent(in) :: file, modstr
    type(parameter_list) :: plist
    type(parameter_list), pointer :: params
    integer :: m
    params => plist%sublist('TESTMESH')
    call params%set ('mesh-file', file)
    if (modstr /= '') then
      read(modstr,*) m
      call params%set ('exodus-block-modulus', m)
    end if
    call init_mesh_manager (plist)
    call report_mesh ('TESTMESH')
  end subroutine run_plist
  subroutine report_mesh (name)
    use mesh_manager, only: unstr_mesh_ptr
    use unstr_mesh_type
    character(*), intent(in) :: name
    type(unstr_mesh), pointer :: mesh
    integer :: j, stat, bm, c, cnt
    integer, allocatable :: nsets(:)
    mesh => unstr_mesh_ptr(name)
    if (.not.associated(mesh)) stop 4
    print '(a,i0)', 'NEW_NCELL ', mesh%ncell_onP
    do j = 1, size(mesh%cell_set_id)
      print '(a,i0)', 'NEW_SET_ID_ENTRY ', mesh%cell_set_id(j)
    end do
    allocate(nsets(mesh%ncell_onP))
    nsets = 0
    do j = 1, size(mesh%cell_set_id)
      call mesh%get_cell_set_bitmask ([mesh%cell_set_id(j)], bm, stat)
      if (stat /= 0) stop 5
      cnt = 0
      do c = 1, mesh%ncell_onP
        if (iand(mesh%cell_set_mask(c), bm) /= 0) then
          cnt = cnt + 1
          nsets(c) = nsets(c) + 1
        end if
      end do
      print '(a,i0,1x,i0)', 'NEW_SET ', mesh%cell_set_id(j), cnt
    end do
    print '(a,i0)', 'NEW_CELLS_IN_NO_SET ', count(nsets == 0)
    print '(a,i0)', 'NEW_CELLS_IN_MULTI_SET ', count(nsets > 1)
  end subroutine report_mesh
end program block_id_driver
F90EOF
$FC $FFLAGS driver.f90 -o driver.o > build.log 2>&1 || { cat build.log >&2; fail "driver compile failed (public interfaces changed?)"; }
$FC -o drv driver.o obj/*.o -L"$TPL/lib" -lpetaca -lexodus -lnetcdf -Wl,-rpath,"$TPL/lib" > build.log 2>&1 || { cat build.log >&2; fail "link failed"; }
echo "verify: harness built"

# ---------------------------------------------------------------- meshes
cd run
base64 -d > cube.cdl.gz <<'B64EOF'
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
dsoQviyWh686bzqH323V6xCB96ZQMpHDwixCp9yzFb4NV0UkTZu7vTwewuIaQctDxOROqzlSakaK9MqjB3X6tcXaP6zm+FXNRSLt
1yR0JeoPP/7+9Ru6D2XC4UTf2u8j6F3/RuKg/sBk5ZcLcoupW6zVhojzdsNbHJr4sHOsO0PeM+J+8P4rSng5CYnhDSW+ISR3kepd
IM+3ftqdonp7iO8HkdmLDdeLAe2yT3fVRy75xNCugeClhMw7Tq4H1twGEl7chvYn7/rMnc4q5QS3nY/TKiuJEu47bdur4h401gPK
lYOrrtYqhzIkf9rIpbo1m7rjpaFiYfqjHimhi9MbXYPlQmroi6tpe3+hj0lRpStu768fcZXD1/0jbk2xOOKrgWHNLeC5PoYi3EE6
3myagNtO6Ia1zYBbbzxNgB5YeouiRBMxa/F1vcMqAp6DJ1n+cDED1RusBdOeBnpgSXquYgcDwJugesfTls6WFAXOjHA/ZOjMG3pU
azBYzcHyLdZnsCCF1Sy8k465GVZ+M7raVJMs3FWBu02+W6gx+8ICAJiFBbOwBl0Uuhks6riaoOGqjvnazOs7kaJiBXQj18YrLdAN
vRvdmyoP8/bu7QOR6vcQvHrMUh9weO0JunnD5QLr3XbMXYjUXQkM7zQcbzcs3lLC62kBC1JYB8+cuxCphwoPkt7gtSwwCwtmYbFo
NeOVnyr2GUtXGO2g24xZEXRLWOHF0wOsdUE33CKBWVhMmPE+Q0u1wDYs2IbNWBCGbmAWFszCgllYMAsLZmEzBtbc4jr/APBxsZ2s
cnmb9TfFdorrcvv0kbGd4rq60vmY2E5xnevpj43tFNf50svjYjuH9Vak++2xncP6tH18bOew7rePj+0c1vG04JGxncM6dHtsbOew
jj7wyNjOYR26PTa2c1j328fHdg7r0O2xsZ3D+rI+9OtjO4f1+zanXxrbOax/SVH5odjOYR3PMx4Z2zms4y3W3xrb9Y+78efT6qo+
x1oJkZhPc5iV8CkX/6u8MVBHirugXom3NqsYTLVWz9szTyGfzvblqIaiHi8ScljEK0rkUxG1ztAN3I3cKEm0DFlakThWZR2hstOx
aeaic2qhrAYwymQNR8AW9zLfFqLLtRImMX54OXWluOWCRCuqfBmOgxz46mE1hm06+bM6+iU+oE98OzvyCTrGzCxRmoN7vVdlTLsZ
oW56US1V7r7IiofrAd7ODLQSETXDN6XrjSFZTCZabuSOMi5BfEsefAPv4vHtu+o/ckEfjD3whVq5ZImX2LniC6YdwTr/e/A/Fw8b
27NIAAA=
B64EOF
gunzip cube.cdl.gz
grep -q 'eb_prop1 = 1, 10001, 200001, 100001 ;' cube.cdl || fail "mesh template corrupt"
"$NCGEN" -k 2 -b -o cube.g cube.cdl || fail "ncgen failed"
sed 's/eb_prop1 = 1, 10001, 200001, 100001 ;/eb_prop1 = 5, 1005, 2, 10005 ;/' cube.cdl > alt.cdl
"$NCGEN" -k 2 -b -o alt.g alt.cdl || fail "ncgen failed"
# cube.g blocks (file order): 1 (16 hex), 10001 (211 tet), 200001 (48 wedge), 100001 (24 pyramid)
# alt.g  blocks (file order): 5 (16 hex), 1005 (211 tet), 2 (48 wedge), 10005 (24 pyramid)

# ---------------------------------------------------------------- checks
python3 - "$SCRATCH/drv" <<'PYEOF'
import subprocess, sys, collections
drv = sys.argv[1]
ok = True
def run(args):
    p = subprocess.run([drv] + args, capture_output=True, text=True, timeout=300)
    return p.returncode, p.stdout + p.stderr
def parse(out):
    leg = {}; ids = []; sets = {}; info = {}
    for line in out.splitlines():
        t = line.split()
        if not t: continue
        if t[0] == 'LEGACY_BLOCK': leg[int(t[1])] = int(t[2])
        elif t[0] == 'NEW_SET_ID_ENTRY': ids.append(int(t[1]))
        elif t[0] == 'NEW_SET': sets[int(t[1])] = int(t[2])
        elif t[0] in ('NEW_NCELL', 'LEGACY_NCELL', 'NEW_CELLS_IN_NO_SET', 'NEW_CELLS_IN_MULTI_SET'):
            info[t[0]] = int(t[1])
    return leg, ids, sets, info
def check(name, args, legacy, sets, inp=None):
    global ok
    if inp is not None:
        open(args[1], 'w').write(inp)
    rc, out = run(args)
    leg, ids, got, info = parse(out)
    errs = []
    if rc != 0 or 'DRIVER_DONE' not in out:
        errs.append('run failed rc=%d' % rc)
    if legacy is not None and leg != legacy:
        errs.append('legacy cell block IDs %s, expected %s' % (leg, legacy))
    if len(ids) != len(set(ids)):
        errs.append('cell_set_id contains duplicates: %s' % ids)
    if sorted(set(ids)) != sorted(sets):
        errs.append('cell_set_id %s, expected set %s' % (sorted(ids), sorted(sets)))
    if got != sets:
        errs.append('cells per cell set %s, expected %s' % (got, sets))
    if info.get('NEW_NCELL') != 299 or info.get('NEW_CELLS_IN_NO_SET') != 0 or info.get('NEW_CELLS_IN_MULTI_SET') != 0:
        errs.append('cell set membership inconsistent: %s' % info)
    if errs:
        ok = False
        print('CHECK %s: FAILED' % name)
        for e in errs: print('   ', e)
        print('    --- output tail ---'); print('\n'.join(out.splitlines()[-25:]))
    else:
        print('CHECK %s: ok' % name)

raw = {1: 16, 10001: 211, 200001: 48, 100001: 24}
alt_raw = {5: 16, 1005: 211, 2: 48, 10005: 24}

check('default-modulus', ['nml', 'a.inp'], {1: 299}, {1: 299},
      "&MESH\n  mesh_file = 'cube.g'\n/\n")
check('explicit-10000', ['nml', 'b.inp'], {1: 299}, {1: 299},
      "&MESH\n  mesh_file = 'cube.g'\n  exodus_block_modulus = 10000\n/\n")
check('modulus-zero-disables', ['nml', 'c.inp'], raw, raw,
      "&MESH\n  mesh_file = 'cube.g'\n  exodus_block_modulus = 0\n/\n")
check('modulus-1000', ['nml', 'd.inp'], {5: 251, 2: 48}, {5: 251, 2: 48},
      "&MESH\n  mesh_file = 'alt.g'\n  Exodus_Block_Modulus = 1000\n/\n")
check('modulus-100000', ['nml', 'e.inp'], {1: 88, 10001: 211}, {1: 88, 10001: 211},
      "&MESH\n  mesh_file = 'cube.g'\n  exodus_block_modulus = 100000\n/\n")
check('default-alt', ['nml', 'f.inp'], {5: 40, 1005: 211, 2: 48}, {5: 40, 1005: 211, 2: 48},
      "&MESH\n  mesh_file = 'alt.g'\n/\n")
check('plist-1000', ['plist', 'alt.g', '1000'], None, {5: 251, 2: 48})
check('plist-10000', ['plist', 'cube.g', '10000'], None, {1: 299})
check('plist-zero', ['plist', 'cube.g', '0'], None, raw)
check('plist-absent', ['plist', 'cube.g'], None, raw)

# negative modulus must be a fatal input error
open('n.inp', 'w').write("&MESH\n  mesh_file = 'cube.g'\n  exodus_block_modulus = -3\n/\n")
rc, out = run(['nml', 'n.inp'])
if rc == 0 or 'MESH_INPUT_OK' in out or 'DRIVER_DONE' in out:
    ok = False
    print('CHECK negative-modulus: FAILED (rc=%d; input was accepted)' % rc)
    print('\n'.join(out.splitlines()[-15:]))
else:
    print('CHECK negative-modulus: ok')
sys.exit(0 if ok else 1)
PYEOF
[[ $? -eq 0 ]] || fail "behavioural checks failed"

echo PASS
exit 0
