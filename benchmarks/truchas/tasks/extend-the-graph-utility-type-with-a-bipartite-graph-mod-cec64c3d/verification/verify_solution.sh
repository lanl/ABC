#!/bin/bash
# Hidden verifier: bipartite-graph (bigraph) support in Truchas GRAPH type.
#
# The full CMake configure of this Truchas revision does not succeed against
# the container's TPL stack, so the GRAPH module (and its module dependency
# closure, resolved from the workspace sources) is compiled directly with
# gfortran, together with a hidden test driver and a stub f90_assert.
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# Locate the source root (workspace may be the repo itself or contain truchas/)
ROOT=""
for cand in "$SRC" "$SRC/truchas"; do
  if [[ -f "$cand/src/truchas/utilities/graph_type.F90" ]]; then ROOT="$cand"; break; fi
done
[[ -n "$ROOT" ]] || fail "cannot find src/truchas/utilities/graph_type.F90 under $SRC"
UTIL="$ROOT/src/truchas/utilities"
PMAP="$ROOT/src/truchas/data_mapping/portage_mapper_type.F90"
[[ -f "$PMAP" ]] || fail "missing $PMAP"

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
command -v $FC >/dev/null 2>&1 || fail "no gfortran"
PY=python3
command -v $PY >/dev/null 2>&1 || fail "no python3"

# ---------------------------------------------------------------------------
# Resolve module dependency closure of graph_type.F90
# ---------------------------------------------------------------------------
$PY - "$ROOT/src/truchas" "$UTIL/graph_type.F90" > "$SCRATCH/order.txt" <<'PYEOF' || fail "dependency resolution failed"
import os, re, sys
root, start = sys.argv[1], sys.argv[2]
modre = re.compile(r'^\s*module\s+(\w+)\s*(!.*)?$', re.I)
usere = re.compile(r'^\s*use\s*(?:,\s*(intrinsic|non_intrinsic)\s*)?(?:::)?\s*(\w+)', re.I)
intrinsic = {'iso_fortran_env','iso_c_binding','ieee_arithmetic','ieee_exceptions','ieee_features','omp_lib','f90_unix'}
mods = {}
for d, _, fs in os.walk(root):
    for f in fs:
        if not f.endswith(('.F90','.f90')): continue
        p = os.path.join(d, f)
        try:
            txt = open(p, errors='replace').read().splitlines()
        except Exception:
            continue
        for line in txt:
            m = modre.match(line)
            if m and m.group(1).lower() != 'procedure':
                mods.setdefault(m.group(1).lower(), p)
def uses(p):
    out = []
    for line in open(p, errors='replace').read().splitlines():
        m = usere.match(line)
        if m:
            if m.group(1) and m.group(1).lower() == 'intrinsic': continue
            n = m.group(2).lower()
            if n in intrinsic: continue
            out.append(n)
    return out
order, seen = [], set()
def visit(p):
    if p in seen: return
    seen.add(p)
    for n in uses(p):
        q = mods.get(n)
        if q is None:
            sys.stderr.write('unresolved module %s used in %s\n' % (n, p)); sys.exit(1)
        if q != p: visit(q)
    order.append(p)
visit(os.path.abspath(start))
print('\n'.join(order))
PYEOF

# ---------------------------------------------------------------------------
# Hidden support sources
# ---------------------------------------------------------------------------
cat > "$SCRATCH/f90_assert_stub.F90" <<'EOF'
subroutine f90_assert (file, line)
  use,intrinsic :: iso_fortran_env, only: error_unit
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  write(error_unit,'(a,i0)') 'ASSERTION FAILED: ' // file // ':', line
  call exit (17)
end subroutine f90_assert
EOF

cat > "$SCRATCH/vt_graph.F90" <<'EOF'
program vt_graph
  use graph_type
  implicit none
  integer :: stat = 0
  character(len=32) :: mode
  if (command_argument_count() < 1) then
    mode = 'main'
  else
    call get_command_argument (1, mode)
  end if
  select case (trim(mode))
  case ('main')
    call t_bigraph_basic
    call t_bigraph_n_gt_m
    call t_bigraph_empty
    call t_bigraph_reinit
    call t_regular_0
    call t_regular_basic
    call t_regular_self
    call t_regular_directed
    call t_comp2
    call t_comp4
    call t_coloring
    if (stat == 0) write(*,'(a)') 'ALLOK'
    call exit (stat)
  case ('clique')
    call refuse_clique
  case ('comp')
    call refuse_comp
  case ('compmask')
    call refuse_compmask
  case ('color')
    call refuse_color
  case ('edge_to_range')
    call bad_edge_to
  case ('edge_to_range_many')
    call bad_edge_to_many
  case ('edge_from_range')
    call bad_edge_from
  case default
    call exit (99)
  end select
  ! Refusal/abort cases must not get here
  write(*,'(a)') 'RETURNED'
  call exit (0)

contains

  subroutine check (cond, msg)
    logical, intent(in) :: cond
    character(*), intent(in) :: msg
    if (.not.cond) then
      stat = 1
      write(*,'(a)') 'CHECKFAIL: ' // msg
    end if
  end subroutine

  subroutine check_adj (g, xexp, aexp, msg)
    type(graph), intent(in) :: g
    integer, intent(in) :: xexp(:), aexp(:)
    character(*), intent(in) :: msg
    integer, allocatable :: xadj(:), adjncy(:)
    call g%get_adjacency (xadj, adjncy)
    if (.not.allocated(xadj) .or. .not.allocated(adjncy)) then
      call check (.false., msg // ': not allocated'); return
    end if
    if (size(xadj) /= size(xexp)) then
      call check (.false., msg // ': wrong xadj size'); return
    end if
    call check (all(xadj == xexp), msg // ': wrong xadj values')
    if (size(adjncy) /= size(aexp)) then
      call check (.false., msg // ': wrong adjncy size'); return
    end if
    call check (all(adjncy == aexp), msg // ': wrong adjncy values')
  end subroutine

  subroutine t_bigraph_basic
    type(graph), allocatable :: g
    allocate(g)
    call g%init (3, 5)
    call check_adj (g, [1,1,1,1], [integer::], 'bigraph_basic empty')
    call g%add_edge (1, [5,4,4])
    call g%add_edge (3, 1)
    call g%add_edge (3, 3)
    call g%add_edge (1, 1)
    call g%add_edge (1, 5)
    call g%add_edge (3, [5])
    call check_adj (g, [1,4,4,7], [1,4,5,1,3,5], 'bigraph_basic')
  end subroutine

  subroutine t_bigraph_n_gt_m
    type(graph) :: g
    call g%init (5, 2)
    call g%add_edge (5, [2,1])
    call g%add_edge (4, 2)
    call g%add_edge (2, 2)
    call g%add_edge (1, 1)
    call check_adj (g, [1,2,3,3,4,6], [1,2,2,1,2], 'bigraph_n_gt_m')
  end subroutine

  subroutine t_bigraph_empty
    type(graph) :: g
    call g%init (0, 4)
    call check_adj (g, [1], [integer::], 'bigraph_empty_domain')
    call g%init (2, 0)
    call check_adj (g, [1,1,1], [integer::], 'bigraph_empty_range')
  end subroutine

  subroutine t_bigraph_reinit
    type(graph) :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    call g%init (2, 6)
    call g%add_edge (1, 6)
    call g%init (3)
    call g%add_edge (1, 3)
    call check_adj (g, [1,2,2,3], [3,1], 'reinit_as_regular adjacency')
    call g%get_components (ncomp, xcomp, comp)
    call check (ncomp == 2, 'reinit_as_regular ncomp')
  end subroutine

  subroutine t_regular_0
    type(graph) :: g
    call g%init (0)
    call check_adj (g, [1], [integer::], 'regular_0')
  end subroutine

  subroutine t_regular_basic
    type(graph), allocatable :: g
    allocate(g)
    call g%init (3)
    call g%add_clique ([3,2,1])
    call g%add_edge (1, [1,2,3])
    call g%add_edge (2, 3)
    call check_adj (g, [1,3,5,7], [2,3,1,3,1,2], 'regular_basic')
  end subroutine

  subroutine t_regular_self
    type(graph), allocatable :: g
    allocate(g)
    call g%init (3, self_edge=.true.)
    call g%add_clique ([3,2])
    call g%add_edge (1, [2,3])
    call g%add_edge (2, 3)
    call check_adj (g, [1,3,6,9], [2,3,1,2,3,1,2,3], 'regular_self')
  end subroutine

  subroutine t_regular_directed
    type(graph) :: g
    call g%init (4, directed=.true.)
    call g%add_edge (1, [2,4])
    call g%add_edge (3, 3)
    call g%add_edge (4, 1)
    call check_adj (g, [1,3,3,3,4], [2,4,1], 'regular_directed')
    call g%init (3, .true., .true.)
    call g%add_edge (2, [2,1])
    call check_adj (g, [1,1,3,3], [1,2], 'regular_directed_self')
  end subroutine

  subroutine t_comp2
    type(graph), allocatable :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init (9)
    call g%add_clique ([1,3,5])
    call g%add_clique ([4,6,8,9])
    call g%get_components (ncomp, xcomp, comp)
    call check (ncomp == 4, 'comp2 ncomp')
    call check (size(xcomp) == 5, 'comp2 xcomp size')
    if (size(xcomp) == 5) call check (all(xcomp == [1,4,5,9,10]), 'comp2 xcomp')
    call check (size(comp) == 9, 'comp2 comp size')
    if (size(comp) == 9) call check (all(comp == [1,3,5,2,4,6,8,9,7]), 'comp2 comp')
    call g%add_edge (2, [5,7])
    call g%add_edge (4, 7)
    call g%get_components (ncomp, xcomp, comp)
    call check (ncomp == 1, 'comp2b ncomp')
  end subroutine

  subroutine t_comp4
    type(graph), allocatable :: g
    integer :: ncomp
    logical :: mask(9)
    integer, allocatable :: xcomp(:), comp(:)
    allocate(g)
    call g%init (9)
    call g%add_clique ([1,3,5])
    call g%add_clique ([4,6,8,9])
    call g%add_edge (2, [5,7])
    call g%add_edge (4, 7)
    mask = .true.
    mask(2) = .false.
    mask(4) = .false.
    call g%get_components (mask, ncomp, xcomp, comp)
    call check (ncomp == 3, 'comp4 ncomp')
    call check (size(xcomp) == 4, 'comp4 xcomp size')
    if (size(xcomp) == 4) call check (all(xcomp == [1,4,7,8]), 'comp4 xcomp')
    call check (size(comp) == 7, 'comp4 comp size')
    if (size(comp) == 7) call check (all(comp == [1,3,5,6,8,9,7]), 'comp4 comp')
  end subroutine

  subroutine t_coloring
    type(graph) :: g
    integer, allocatable :: vcolor(:), xadj(:), adjncy(:)
    integer :: ncolor, j, k
    call g%init (6)
    call g%add_clique ([1,2,3])
    call g%add_edge (3, 4)
    call g%add_edge (4, [5,6])
    call g%add_edge (5, 6)
    call g%vertex_coloring (vcolor, ncolor)
    call check (allocated(vcolor), 'coloring allocated')
    if (.not.allocated(vcolor)) return
    call check (size(vcolor) == 6, 'coloring size')
    call check (ncolor == 3, 'coloring ncolor')
    call check (all(vcolor >= 1 .and. vcolor <= ncolor), 'coloring range')
    call g%get_adjacency (xadj, adjncy)
    do j = 1, 6
      do k = xadj(j), xadj(j+1)-1
        call check (vcolor(j) /= vcolor(adjncy(k)), 'coloring proper')
      end do
    end do
  end subroutine

  subroutine refuse_clique
    type(graph) :: g
    call g%init (4, 4)
    call g%add_clique ([1,2,3])
  end subroutine

  subroutine refuse_comp
    type(graph) :: g
    integer :: ncomp
    integer, allocatable :: xcomp(:), comp(:)
    call g%init (3, 3)
    call g%add_edge (1, 2)
    call g%get_components (ncomp, xcomp, comp)
  end subroutine

  subroutine refuse_compmask
    type(graph) :: g
    integer :: ncomp
    logical :: mask(3)
    integer, allocatable :: xcomp(:), comp(:)
    call g%init (3, 3)
    call g%add_edge (1, 2)
    mask = .true.
    call g%get_components (mask, ncomp, xcomp, comp)
  end subroutine

  subroutine refuse_color
    type(graph) :: g
    integer, allocatable :: vcolor(:)
    integer :: ncolor
    call g%init (3, 3)
    call g%add_edge (1, 2)
    call g%vertex_coloring (vcolor, ncolor)
  end subroutine

  subroutine bad_edge_to
    type(graph) :: g
    call g%init (3, 5)
    call g%add_edge (1, 6)
  end subroutine

  subroutine bad_edge_to_many
    type(graph) :: g
    call g%init (3, 5)
    call g%add_edge (2, [5,6])
  end subroutine

  subroutine bad_edge_from
    type(graph) :: g
    call g%init (3, 5)
    call g%add_edge (4, 1)
  end subroutine

end program vt_graph
EOF

# ---------------------------------------------------------------------------
# Extract add_node_to_cell from the portage mapper and wrap it for testing
# ---------------------------------------------------------------------------
$PY - "$PMAP" > "$SCRATCH/n2c_body.inc" <<'PYEOF' || fail "could not extract add_node_to_cell"
import re, sys
lines = open(sys.argv[1], errors='replace').read().splitlines()
openre = re.compile(r'^\s*(?:(?:recursive|pure|elemental|impure|module)\s+)*(subroutine|function)\s+(\w+)', re.I)
endre = re.compile(r'^\s*end\s*(subroutine|function)\b', re.I)
start = None
for i, l in enumerate(lines):
    m = openre.match(l)
    if m and m.group(2).lower() == 'add_node_to_cell':
        start = i; break
if start is None: sys.exit(1)
depth = 0
out = []
for l in lines[start:]:
    code = l.split('!')[0]
    if openre.match(code) and not endre.match(code):
        depth += 1
    elif endre.match(code):
        depth -= 1
    out.append(l)
    if depth == 0: break
if depth != 0: sys.exit(1)
print('\n'.join(out))
PYEOF

{
cat <<'EOF'
module vt_n2c_mod
  use,intrinsic :: iso_c_binding
  implicit none
  type :: serial_mesh
    integer(c_int) :: num_cell, num_face, num_node
    integer(c_int), allocatable :: xcnode(:), cnode(:)
    integer(c_int), allocatable :: xcface(:), cface(:)
    integer(c_int), allocatable :: xfnode(:), fnode(:)
    integer(c_int), allocatable :: xncell(:), ncell(:)
    real(c_double), allocatable :: coord(:,:)
    integer(c_int), allocatable :: cfdir(:)
    integer(c_int), allocatable :: blockid(:)
  end type serial_mesh
contains
EOF
cat "$SCRATCH/n2c_body.inc"
cat <<'EOF'
end module vt_n2c_mod

program vt_n2c
  use vt_n2c_mod
  implicit none
  type(serial_mesh) :: m
  integer :: stat
  stat = 0
  ! 4 nodes, 6 cells (more cells than nodes)
  m%num_node = 4
  m%num_cell = 6
  m%num_face = 0
  m%xcnode = [1,4,7,10,13,16,19]
  m%cnode = [1,2,3, 2,3,4, 1,3,4, 1,2,4, 4,3,2, 3,1,2]
  call add_node_to_cell (m)
  if (.not.allocated(m%xncell) .or. .not.allocated(m%ncell)) then
    write(*,'(a)') 'N2C: not allocated'; call exit (1)
  end if
  if (size(m%xncell) /= 5) then
    write(*,'(a)') 'N2C: wrong xncell size'; call exit (1)
  end if
  if (any(m%xncell /= [1,5,10,15,19])) stat = 1
  if (size(m%ncell) /= 18) then
    write(*,'(a)') 'N2C: wrong ncell size'; call exit (1)
  end if
  if (any(m%ncell /= [1,3,4,6, 1,2,4,5,6, 1,2,3,5,6, 2,3,4,5])) stat = 1
  if (stat == 0) write(*,'(a)') 'N2COK'
  call exit (stat)
end program vt_n2c
EOF
} > "$SCRATCH/vt_n2c.F90"

# ---------------------------------------------------------------------------
# Build in two flavours: debug (assertions + bounds checking) and release
# ---------------------------------------------------------------------------
build() {
  local flavour=$1; shift
  local dir="$SCRATCH/$flavour"
  mkdir -p "$dir"
  local objs=()
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    local o="$dir/$(basename "${f%.*}").o"
    ( cd "$dir" && $FC "$@" -cpp -ffree-line-length-none -fimplicit-none \
        -I"$UTIL" -I"$(dirname "$f")" -c "$f" -o "$o" ) >"$dir/build.log" 2>&1 \
      || { cat "$dir/build.log"; return 1; }
    objs+=("$o")
  done < "$SCRATCH/order.txt"
  ( cd "$dir" && $FC "$@" -c "$SCRATCH/f90_assert_stub.F90" -o f90_assert_stub.o ) >>"$dir/build.log" 2>&1 \
    || { cat "$dir/build.log"; return 1; }
  ( cd "$dir" && $FC "$@" -cpp -ffree-line-length-none "$SCRATCH/vt_graph.F90" "${objs[@]}" f90_assert_stub.o -o vt_graph ) >>"$dir/build.log" 2>&1 \
    || { echo "--- test driver failed to compile:"; tail -n 40 "$dir/build.log"; return 1; }
  ( cd "$dir" && $FC "$@" -cpp -ffree-line-length-none "$SCRATCH/vt_n2c.F90" "${objs[@]}" f90_assert_stub.o -o vt_n2c ) >>"$dir/build.log" 2>&1 \
    || { echo "--- add_node_to_cell harness failed to compile:"; tail -n 40 "$dir/build.log"; return 1; }
  return 0
}

DEBUG_FLAGS=(-g -O0 -fcheck=bits,bounds,do,mem,pointer)
RELEASE_FLAGS=(-O3 -DNDEBUG)

build debug "${DEBUG_FLAGS[@]}" || fail "debug build failed"
build release "${RELEASE_FLAGS[@]}" || fail "release build failed"

for flavour in debug release; do
  d="$SCRATCH/$flavour"
  out=$(timeout 60 "$d/vt_graph" main 2>&1); rc=$?
  echo "$out" | sed "s/^/[$flavour main] /"
  [[ $rc -eq 0 ]] && grep -qx 'ALLOK' <<<"$out" || fail "$flavour: functional graph checks failed (rc=$rc)"

  for c in clique comp compmask color; do
    out=$(timeout 60 "$d/vt_graph" $c 2>&1); rc=$?
    if [[ $rc -eq 0 ]] || grep -qx 'RETURNED' <<<"$out"; then
      fail "$flavour: '$c' on a bipartite graph did not terminate with an error"
    fi
    echo "[$flavour $c] refused (rc=$rc)"
  done

  out=$(timeout 60 "$d/vt_n2c" 2>&1); rc=$?
  echo "$out" | sed "s/^/[$flavour n2c] /"
  [[ $rc -eq 0 ]] && grep -qx 'N2COK' <<<"$out" || fail "$flavour: add_node_to_cell produced wrong connectivity or aborted (rc=$rc)"
done

# Out-of-range edges must trip assertions in the debug (assertions-enabled) build
d="$SCRATCH/debug"
for c in edge_to_range edge_to_range_many edge_from_range; do
  out=$(timeout 60 "$d/vt_graph" $c 2>&1); rc=$?
  if [[ $rc -eq 0 ]] || grep -qx 'RETURNED' <<<"$out"; then
    fail "debug: '$c' was not rejected"
  fi
  echo "[debug $c] rejected (rc=$rc)"
done

echo PASS
exit 0
