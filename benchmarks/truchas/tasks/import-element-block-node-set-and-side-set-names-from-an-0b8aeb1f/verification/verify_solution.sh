#!/bin/bash
# Hidden verifier: Exodus entity names imported into exodus_mesh / unstr_mesh / simpl_mesh
set -uo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [[ -f "$SRC/CMakeLists.txt" && -d "$SRC/src/truchas" ]]; then
  TSRC="$SRC"
elif [[ -f "$SRC/truchas/CMakeLists.txt" && -d "$SRC/truchas/src/truchas" ]]; then
  TSRC="$SRC/truchas"
else
  echo "cannot locate Truchas source tree under $SRC"
  echo FAIL
  exit 1
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "VERIFY: $*"; echo FAIL; exit 1; }

export TRUCHAS_SOURCE_DIR="$TSRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
export PATH="$TRUCHAS_TPL_DIR/bin:$PATH"

echo "== configure"
/opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1 \
  || { tail -40 "$SCRATCH/configure.log"; fail "configure failed"; }
echo "== build"
/opt/truchas-tools/build-truchas.sh > "$SCRATCH/build.log" 2>&1 \
  || { grep -B2 -A8 -i "error" "$SCRATCH/build.log" | head -80; fail "build failed"; }

B="$TRUCHAS_BUILD_DIR"
LIB="$B/src/truchas/libtruchas.so"
[[ -f "$LIB" ]] || fail "libtruchas.so not built"
MODDIR="$B/modules"
[[ -d "$MODDIR" ]] || fail "module directory not found"

# ---- hidden test meshes (Exodus files)
MESHDIR="$SCRATCH/meshes"
mkdir -p "$MESHDIR"
base64 -d > "$SCRATCH/meshes.tgz" <<'B64EOF'
H4sIAAAAAAAAA+1dO3gbxxFe8U2IAqknH3JM0JJsKaIkABRJk3kQ1sOx8rQdOXGeEAgeRXwCARo4
WpS/FCpUpEjhMkUKfV9cuFThwh1RpEjhwl1SuHChIkUKlSpSZOduRzeYe+yBL1DSzvcNB7szO7O7
d7e43X+xrBRWraULK9bGRWujKnaH0pJmZi6DzMxOp6mEj9PZ2bRw/k7NzGQyWZHOZDPT0yKV3qX6
NNF63S7UUilxu1b9KMpOp39O6eq1tw+ojwnJIyDLViVft2ulym0nf0JyH+SVSxVLfn5Pctdydb0G
UnK/XVq1ZAFrzXPbW1lfzS+VVuFzJ9hAulJdsuqu/gL4hDyrbIHREMR10/nF8h3HpkNyUuWVKpCd
cfL7JA8qf/k1qyb1Gcxvts+G2Wcx/xDWK1+3bFU3iHsQ7Sv1DLaB5GUxzylfLzWVh/wBL99xcAzb
t7SscoR4l9llfXbZQLspVXfPbsqxS2HeR4V8zSo6eQfw2lXkcy4/vwW+JPdAewprpfzHVq1eqlbA
thvsc/ff+y9cP19+7u//gvtjuVwt2PLOyK9VSxU7f7daW5L1+sRS98IBVbf+5VLZQgXRAR1dLWyU
VqEvZZ3ysnK37RVqk4OYdskuW971SBfXF0v2WefvHAxXF1at+gqMWefmU+nZS+m5S9l0+vJ8KpOd
z87MZ6HnDkoehz5x7s+7K1Xl8IC6Rkg9bp3HvoR6W4vyTi7Y6+pagm0vse1ybfv+ClLartWqaxli
N6A+d6n+hrp33LjWVPYhyGK1UrGKdkbZOH1GyvfDc5G3762RPuh65/qHb7p+nG7+nPjJKpuEancL
fvrBT3+l7mv3gL/dCSemtKXtHojX7sQjpyw8a+5DBfaHWAzpJwHX4dBSqW7nlwtFG59Avz1cNzle
Jf5B/GaVXTLA7zfcb9bzmwzw+x/ol7q/Xwb9vqHLRV+9uV8GY/QLlAWbPuc61Z/1yxCLIceAgyNO
DG9MCbNbaW5nnfbf4eZ2dtyX9l+S+Nh/R/x+k2+S+FF2f+bxST8f9cdP/pvEn1J2x5jflKz6hyR+
lN0Gjz/lxT/eHN/pEniWu4tVOZK5+R3KV3ezbZds/xGwTbjjq7R3bwoYS06ocpQg/UCqvoYy4N8Z
8OpNMbi9rMLwTeGOLWgN+TC2DPt9DzvXTj6P1HYg2Hbk+8K9R6ntYICtfJ5GGgKvyWphTfVdD+vr
nBCjDyCeYwdfPNG28JwOuM9pk203s/1CjsX4XYDjCzxgKcnnJU8K950Ex7mTwn1vAd0bks8pG9DB
eHhY2Uyo/DOSv6PKQD7cE8eUDsqeUjYnVdkhZfOq5O8K991lPKA+oHtd8lllw+szrvJPS34loD4X
VNnXlA2vT1JdrzHJo8L7HoPvjT6lg/HxqLLpVNezW9mMqny43ieE953Tq67XmCp7RNn0q7Jdyob3
N68P729eH97fvD68v3l98H7Avsf2dyw8EQ5xqXxB+a4ImwOEj6u60HgdijsVdwlvfEDuIdxLuI/w
AeG94+Dz30l847PQRT53kLxOktcZ1h4jjdwLKdzxATlB+CDhAcKHFCeFN3YADynG56NHeM9Ij/Du
/R7hPSs9QvM8tbt/jHy5pfDuS/zOwHsf7/kexvT7pLvd9d+vctPr36Y0z0faKf9h8XTxOXH7BVaO
p3XxAu67QH9h+pySDZbfYDLH9DwdZqfLD5O6eLmQ/DC9TvL4nLheZ+8r37czMow2nwZLnV1cfVh+
TtVr4Wlzmudz/U6lef7VD67cuBncNJfmLqaj1EJ4q4khBmSJMZg2ogMIcU9n8InOQKyvwUr2Yrla
vJO/W7JX8oV8uVq5nV+y6sVaac0ufWy566uL1r1qZSk/FV7d9lGxWqtYtW25uFEpW3bqSnW9slSo
aft1N6gAa+j33N5HJMDtenulYOetjaJlLdVlolSz7+Xtu9V8caVQqzc74e8KOKfEOSS+Y+M7NX+X
aHd5mLfDPBvm6zC3p/NomPfjXB/m+LD2AesdsJ6Cc3lYC4F1D1jrgLUPWO+AtRRYP4E1EVgHgfUV
XG+5EPvyGIqkioP/2pbdNvw3m51N+/HfmYzBf/eC9gn+e0vEx3/htgjCf7t89tkw+yza7xX+e1b4
8d8N4cd/m+2ygXYAZwwJP/6bFi8L/iuHqyb8d+5SJq3w3/Tc/PTcfAawqhbx3zMNER//fSi2jv9S
3LYV/Lf75vWb77/1rB7QhL5HxFcrGHCAr4PgKyYOnHTibg0HTrqYlRYHTsL1aAEHTn5F/EbgwMnH
3G80DpyEmXNMHHjQWevfGg48CO9NOhz4obRLCT0ODHas/6Jw4E5pO3SLxA/Dd6XfYzR+lJ0vfjgO
DPGP0/hh+G5OvkrS+FF2t3j8CBz4vrSXdY6LA5+EOrSIA48Dft0CDjz+jYiNA6dyIjYOnHL2S8TD
gSfeEVocGPruNefZ1+PAYHvqLyI2DnwGnxtgHNMQC0b8FNPw+TyxO0/0A+rzSZVGLHKSpBHHhfHz
DVIe04jHIsZ5jugPE/8J4eGkkySN9YN7FeY/Z1QepjE+zp9OEv1x4WHFx1R9J4h+hMSHseAUqR+m
sfyQ8neG6I+z8odJfExj+ykOPknS2D6c100Q/bjw5m2vimbsHNPYfoqhT5I0xn9dNM8FMY3+cd54
jujx+kGZV4SHxU+SNMaHNM5BJ0ka/eP8dYLo8fpBGcTv0T/F81GPc9pJkkb/OA8+Q/R4/aAMfk/h
nBrT8HlQeO83g0TfqT73C/KORvR9wsPx4dk/RMpjGvF4xKSPEn038Y/rCP1Ej/HBJ4wJuDYwRtIY
H9cd+om+V3h7BdT72rP2Yxrjw9iBaxFjJI3lcT/DMNH3svLdJD6msf10H8QYSWP7cDwZJfoR4a1/
HBTNeycwje2neyjGSBrj43gySPQDxH9CNO+7wDTWD8cL9I9pjI/jzTDRHyf+j6nrNUr0eP2gDI4n
6H+IlEf9YVI/TKP/IeHt+RgjaWx/O/aBUNyZronRtTDaLuyz3Vr7uij5knDnfDhv0kn8HNd+R2S7
8UIjjTRy61ISTBth6gbTJ8DEpiXPSJ6VDOssc5LnJX9PMuwx/YHkH4IL4a7lwDLDFclXJcOM97rk
tyX/SDLML34s+SeSfyb558L9vQOsMf5SMkB5v5L8a8m/kfxbyb+X/AfJeeGuG+72OMbHzZbS7b5+
Rhpp5LbGP3z/x3VVeIeGd0l8P7wh+aeSfyH5fckfSIa1nt9J/qPwjyktvY+1u/1GBstN7/5oSvN8
pJ3yHxZPF58Tt19g5XhaFy/guQn0F6bPKdlg+Q0mc0zP02F2uvwwqYuXC8kP0+skj8+J63X2vvJm
H1qk/T7ah/YM1Qw1eAZ1BtNe7EMrV+/yfWi1gr0i8wK3o/kd2Ja93a1pa6XKNj3sA6qu22XLztfX
a8uFotq75+4dA7R9KuvsGisUbYtvHUPSXu049DzuA6NrYbs9V4V3PZyvwjsfzlnh3e9d4c5b4R0Q
567wLojzV3gnxDksvBviPBbeEXEua/rf9P+e7oNcKxdKlfae/3I5LXV8/9/sZbP/by+I7f+D+9Sc
//Jinf8C4xSMY+3a77dTZ7nAeBlzL98IfPfE3MvX+63Y8l6+XjgjZAfOcul9Qvxs4yyXPvATcw9f
vxNza3v4+p+KeGe5wOdWznIZIH6jznI5zf1qznKBr5KYe/gSzp6nre3hS7hnd2jPckncErHOcnHO
zGnlLBdB4kec0XLoPokfZfc1j685yyVF4kec0TL0kMSPsmvw+NFnuQx9K2Lv4TsMtq2e5eLsj4+/
h+/E3571R+TZKM7Wu5jnqAznROz9c8P3hX//nOxXc46KMOeomHNUzDkRRrZZCnOOipFGRj0ffE3O
nKOyA3LT69+mNM9H2in/YfF08Tlx+wVWjqd18QLuu0B/Yfqckg2W32Ayx/Q8HWanyw+Tuni5kPww
vU7y+Jy4XmfvK2/w60j7fYRfPxfnqIjtYz7tLv/cYU6G9g/V7aULzlJWG/G/2Snf+R/ZdNbgf3tB
++T8DxjHDP63+///Aa7lfj//A9rRhv//MArn0Jv//+C1OwAzNP//QZj//2D+/8P++P8P11r4/w9g
+z8R79wPWYeRnIiFW458JmLjliOPRWzccvS0MLilwS0NbmlwSyP3pRQGtzTSyKjnw+CWuyA3vf5t
SvN8pJ3yHxZPF58Tt19g5XhaFy/gvgv0F6bPKdlg+Q0mc0zP02F2uvwwqYuXC8kP0+skj8+J63X2
vvIGt4y0N7glJT1uuVxeLy1FGXxcjdZLqmQ0BtZGoWiX7/H/XeD+CjW/Ae1c3PZ/XrhbKJe1Ru3G
WF9YjHaxXKjc2WUEUIf/zVz2/f5vOj1l8L+9IPP7vxce/3tRfv/XCpYH69JxsTz4mtwqlgffXDuB
5dnEz3awPPATF8tzYm4Ry/uTiIflPRCtYXmfEr9RWN7n3K8Gy/tCxP/931di67//o1hW1O/6Hot4
WN5l0RqW94DEj8Loukj8KLubPL4Gy/uMxI/C6E6T+FF213h8DZYHz3JcLA9MWsXy4Pd8rWB5KRGM
5XFbwOecaxeA5QXZ/lMEY3kBdRjx8OVofA50cbG8RyI2ljfyRBgsz2B5BsszWJ6R+1IKg+UZaWTU
82GwvF2Qm17/NqV5PtJO+Q+Lp4vPidsvsHI8rYsXcN8F+gvT55RssPwGkzmm5+kwO11+mNTFy4Xk
h+l1ksfnxPU6e195g+VF2hssj1Ks3yC+TNRuLO6FxfIMGTJkyJChuPR/4QwHFQCgAAA=
B64EOF
tar -xzf "$SCRATCH/meshes.tgz" -C "$MESHDIR" || fail "could not unpack test meshes"

# ---- hidden test programs
TDIR="$SCRATCH/tests"; mkdir -p "$TDIR"
cat > "$TDIR/exo_names_test.F90" <<'F90EOF'
program exo_names_test
  use exodus_mesh_type
  use exodus_mesh_io, only: read_exodus_mesh
  use exodus_mesh_factory, only: create_rect_exodus_mesh
  use,intrinsic :: iso_fortran_env, only: output_unit, r8 => real64
  implicit none
  integer :: status = 0
  character(256) :: dir
  call get_command_argument(1, dir)
  call test_file(trim(dir)//'/named-hex.exo', &
      [character(64) :: 'upper_block_with_a_long_descriptive_name_beyond_32', ''], &
      [character(64) :: '', 'corner'], &
      [character(64) :: 'Inlet Boundary', '', 'a_very_long_side_set_name_that_exceeds_thirty_two_chars'], 'named-hex')
  call test_file(trim(dir)//'/named-tet.exo', &
      [character(64) :: 'lower_block_with_a_rather_long_descriptive_name', 'tet2'], &
      [character(64) :: 'pin', ''], &
      [character(64) :: '', 'outlet_surface_name_exceeding_32_characters', 'x'], 'named-tet')
  call test_file(trim(dir)//'/plain-hex.exo', &
      [character(64) :: '', ''], [character(64) :: '', ''], [character(64) :: '', '', ''], 'plain-hex')
  call test_file(trim(dir)//'/std-names.exo', &
      [character(64) :: 'fluid', 'void'], [character(64) :: 'n1', 'exactly_thirty_two_characters_xx'], &
      [character(64) :: 'boundary', '', 'wall'], 'std-names')
  call test_file(trim(dir)//'/blank-names.exo', &
      [character(64) :: '', ''], [character(64) :: '', ''], [character(64) :: '', '', ''], 'blank-names')
  call test_internal
  if (status == 0) then
    write(output_unit,'(a)') 'EXO_NAMES_TEST: ALL PASSED'
  else
    write(output_unit,'(a)') 'EXO_NAMES_TEST: FAILURES'
    error stop 1
  end if
contains
  subroutine check(ok, what)
    logical, intent(in) :: ok
    character(*), intent(in) :: what
    if (ok) then
      write(output_unit,'(a)') 'Passed: ' // what
    else
      write(output_unit,'(a)') 'FAILED: ' // what
      status = 1
    end if
  end subroutine
  logical function same(name, expect)
    character(:), allocatable, intent(in) :: name
    character(*), intent(in) :: expect
    same = .false.
    if (.not.allocated(name)) return
    if (len(name) /= len_trim(expect)) return
    same = (name == trim(expect))
  end function
  subroutine test_file(path, eb, ns, ss, label)
    character(*), intent(in) :: path, label
    character(*), intent(in) :: eb(:), ns(:), ss(:)
    type(exodus_mesh) :: mesh
    integer :: stat, n
    character(:), allocatable :: errmsg
    call read_exodus_mesh(path, mesh, stat, errmsg)
    call check(stat == 0, label // ': read')
    if (stat /= 0) return
    call check(size(mesh%eblk) == size(eb), label // ': num eblk')
    call check(size(mesh%nset) == size(ns), label // ': num nset')
    call check(size(mesh%sset) == size(ss), label // ': num sset')
    if (status /= 0) return
    do n = 1, size(eb)
      call check(same(mesh%eblk(n)%name, eb(n)), label // ': eblk name')
    end do
    do n = 1, size(ns)
      call check(same(mesh%nset(n)%name, ns(n)), label // ': nset name')
    end do
    do n = 1, size(ss)
      call check(same(mesh%sset(n)%name, ss(n)), label // ': sset name')
    end do
  end subroutine
  subroutine test_internal
    type(exodus_mesh) :: m2, m3
    integer :: n
    call create_rect_exodus_mesh(m2, [0.0_r8, 0.0_r8], [1.0_r8, 2.0_r8], [2, 3])
    call create_rect_exodus_mesh(m3, [0.0_r8, 0.0_r8, 0.0_r8], [1.0_r8, 2.0_r8, 3.0_r8], [2, 3, 2])
    do n = 1, size(m2%eblk)
      call check(same(m2%eblk(n)%name, ''), 'internal-2d: eblk name')
    end do
    do n = 1, size(m2%nset)
      call check(same(m2%nset(n)%name, ''), 'internal-2d: nset name')
    end do
    do n = 1, size(m2%sset)
      call check(same(m2%sset(n)%name, ''), 'internal-2d: sset name')
    end do
    do n = 1, size(m3%eblk)
      call check(same(m3%eblk(n)%name, ''), 'internal-3d: eblk name')
    end do
    do n = 1, size(m3%nset)
      call check(same(m3%nset(n)%name, ''), 'internal-3d: nset name')
    end do
    do n = 1, size(m3%sset)
      call check(same(m3%sset(n)%name, ''), 'internal-3d: sset name')
    end do
  end subroutine
end program
F90EOF
cat > "$TDIR/bcast_char_test.F90" <<'F90EOF'
program bcast_char_test
  use parallel_communication
  use,intrinsic :: iso_fortran_env, only: output_unit
  implicit none
  integer :: status = 0
  logical :: pass
  character(:), allocatable :: a, x
  call init_parallel_communication
  a = 'Hello, world of meshes!'
  ! 1: to unallocated
  if (allocated(x)) deallocate(x)
  if (is_IOP) x = a
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == len(a) .and. x == a)
  call res(pass, 'unallocated dest')
  ! 2: to longer allocated
  deallocate(x)
  if (is_IOP) then; x = a; else; x = 'this destination string is much longer than the source'; end if
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == len(a) .and. x == a)
  call res(pass, 'longer dest')
  ! 3: to shorter allocated
  deallocate(x)
  if (is_IOP) then; x = a; else; x = 'ab'; end if
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == len(a) .and. x == a)
  call res(pass, 'shorter dest')
  ! 4: same length
  deallocate(x)
  if (is_IOP) then; x = a; else; x = repeat('Z', len(a)); end if
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == len(a) .and. x == a)
  call res(pass, 'same-length dest')
  ! 5: zero length to unallocated
  deallocate(x)
  if (is_IOP) x = ''
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == 0)
  call res(pass, 'zero-length to unallocated')
  ! 6: zero length to allocated
  deallocate(x)
  if (is_IOP) then; x = ''; else; x = 'nonempty'; end if
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (len(x) == 0)
  call res(pass, 'zero-length to allocated')
  ! 7: unallocated to allocated
  deallocate(x)
  if (.not.is_IOP) x = 'stale'
  call broadcast_alloc_char(x)
  call res(.not.allocated(x), 'unallocated to allocated')
  ! 8: unallocated to unallocated
  if (allocated(x)) deallocate(x)
  call broadcast_alloc_char(x)
  call res(.not.allocated(x), 'unallocated to unallocated')
  ! 9: IOP value unchanged
  x = a
  call broadcast_alloc_char(x)
  pass = .false.; if (allocated(x)) pass = (x == a .and. len(x) == len(a))
  call res(pass, 'repeat bcast')
  if (status == 0) then
    if (is_IOP) write(output_unit,'(a)') 'BCAST_CHAR_TEST: ALL PASSED'
    call halt_parallel_communication
  else
    if (is_IOP) write(output_unit,'(a)') 'BCAST_CHAR_TEST: FAILURES'
    call halt_parallel_communication
    error stop 1
  end if
contains
  subroutine res(pass, name)
    logical, intent(in) :: pass
    character(*), intent(in) :: name
    if (global_all(pass)) then
      if (is_IOP) write(output_unit,'(a)') 'Passed: ' // name
    else
      status = 1
      if (is_IOP) write(output_unit,'(a)') 'FAILED: ' // name
    end if
  end subroutine
end program
F90EOF
cat > "$TDIR/dist_names_test.F90" <<'F90EOF'
program dist_names_test
  use,intrinsic :: iso_fortran_env, only: output_unit, r8 => real64
  use parallel_communication
  use truchas_env, only: prefix, overwrite_output
  use truchas_logging_services
  use parameter_list_type
  use unstr_mesh_factory, only: unstr_mesh, new_unstr_mesh
  use simpl_mesh_factory, only: simpl_mesh, new_simpl_mesh
  implicit none
  integer :: status = 0
  character(256) :: dir
  call init_parallel_communication
  overwrite_output = .true.
  prefix = 'dist_names'
  call TLS_initialize
  call TLS_set_verbosity(TLS_VERB_SILENT)
  call get_command_argument(1, dir)

  ! hex file: element block IDs in file order are [12, 11]; names [long, '']
  call test_unstr_file(trim(dir)//'/named-hex.exo', 'unstr named-hex', &
      [11, 12], [character(64) :: '', 'upper_block_with_a_long_descriptive_name_beyond_32'], &
      [21, 22, 23], [character(64) :: 'Inlet Boundary', '', 'a_very_long_side_set_name_that_exceeds_thirty_two_chars'], &
      [31, 32], [character(64) :: '', 'corner'])
  call test_unstr_file(trim(dir)//'/named-tet.exo', 'unstr named-tet', &
      [11, 12], [character(64) :: 'lower_block_with_a_rather_long_descriptive_name', 'tet2'], &
      [21, 22, 23], [character(64) :: '', 'outlet_surface_name_exceeding_32_characters', 'x'], &
      [31, 32], [character(64) :: 'pin', ''])
  call test_unstr_file(trim(dir)//'/plain-hex.exo', 'unstr plain-hex', &
      [11, 12], [character(64) :: '', ''], &
      [21, 22, 23], [character(64) :: '', '', ''], &
      [31, 32], [character(64) :: '', ''])
  call test_unstr_file(trim(dir)//'/std-names.exo', 'unstr std-names', &
      [11, 12], [character(64) :: 'fluid', 'void'], &
      [21, 22, 23], [character(64) :: 'boundary', '', 'wall'], &
      [31, 32], [character(64) :: 'n1', 'exactly_thirty_two_characters_xx'])
  call test_simpl_file(trim(dir)//'/named-tet.exo', 'simpl named-tet', &
      [11, 12], [character(64) :: 'lower_block_with_a_rather_long_descriptive_name', 'tet2'], &
      [21, 22, 23], [character(64) :: '', 'outlet_surface_name_exceeding_32_characters', 'x'], &
      [31, 32], [character(64) :: 'pin', ''])
  call test_internal

  if (status == 0) then
    if (is_IOP) write(output_unit,'(a)') 'DIST_NAMES_TEST: ALL PASSED'
    call halt_parallel_communication
  else
    if (is_IOP) write(output_unit,'(a)') 'DIST_NAMES_TEST: FAILURES'
    call halt_parallel_communication
    error stop 1
  end if

contains

  subroutine res(pass, name)
    logical, intent(in) :: pass
    character(*), intent(in) :: name
    if (global_all(pass)) then
      if (is_IOP) write(output_unit,'(a)') 'Passed: ' // name
    else
      status = 1
      if (is_IOP) write(output_unit,'(a)') 'FAILED: ' // name
    end if
  end subroutine

  logical function same(name, expect)
    character(:), allocatable, intent(in) :: name
    character(*), intent(in) :: expect
    same = .false.
    if (.not.allocated(name)) return
    if (len(name) /= len_trim(expect)) return
    same = (name == trim(expect))
  end function

  !! Look up the name for the given ID
  subroutine check_sets(label, ids, names_ok, eid, ename)
    character(*), intent(in) :: label
    integer, intent(in) :: ids(:), eid(:)
    logical, intent(in) :: names_ok(:)
    character(*), intent(in) :: ename(:)
    logical :: pass
    integer :: i
    pass = (size(ids) == size(eid))
    if (pass) then
      do i = 1, size(eid)
        pass = pass .and. (count(ids == eid(i)) == 1)
      end do
    end if
    if (pass) pass = (size(names_ok) == size(eid))
    if (pass) pass = all(names_ok)
    call res(pass, label)
  end subroutine

  logical function name_ok(ids, i, name, eid, ename)
    integer, intent(in) :: ids(:), i, eid(:)
    character(:), allocatable, intent(in) :: name
    character(*), intent(in) :: ename(:)
    integer :: j
    name_ok = .false.
    if (i > size(ids)) return
    do j = 1, size(eid)
      if (ids(i) == eid(j)) name_ok = same(name, ename(j))
    end do
  end function

  subroutine test_unstr_file(path, label, cid, cname, fid, fname, nid, nname)
    character(*), intent(in) :: path, label
    integer, intent(in) :: cid(:), fid(:), nid(:)
    character(*), intent(in) :: cname(:), fname(:), nname(:)
    type(parameter_list) :: params
    type(unstr_mesh), pointer :: mesh
    integer :: stat, i
    logical, allocatable :: ok(:)
    character(:), allocatable :: errmsg
    call params%set('mesh-file', path)
    mesh => new_unstr_mesh(params, stat, errmsg)
    call res(stat == 0, label // ': create')
    if (stat /= 0) return
    allocate(ok(size(mesh%cell_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%cell_set_id, i, mesh%cell_set_name(i)%s, cid, cname)
    end do
    call check_sets(label // ': cell sets', mesh%cell_set_id, ok, cid, cname)
    deallocate(ok)
    allocate(ok(size(mesh%face_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%face_set_id, i, mesh%face_set_name(i)%s, fid, fname)
    end do
    call check_sets(label // ': face sets', mesh%face_set_id, ok, fid, fname)
    deallocate(ok)
    allocate(ok(size(mesh%node_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%node_set_id, i, mesh%node_set_name(i)%s, nid, nname)
    end do
    call check_sets(label // ': node sets', mesh%node_set_id, ok, nid, nname)
  end subroutine

  subroutine test_simpl_file(path, label, cid, cname, fid, fname, nid, nname)
    character(*), intent(in) :: path, label
    integer, intent(in) :: cid(:), fid(:), nid(:)
    character(*), intent(in) :: cname(:), fname(:), nname(:)
    type(parameter_list) :: params
    type(simpl_mesh), pointer :: mesh
    integer :: stat, i
    logical, allocatable :: ok(:)
    character(:), allocatable :: errmsg
    call params%set('mesh-file', path)
    mesh => new_simpl_mesh(params, stat, errmsg)
    call res(stat == 0, label // ': create')
    if (stat /= 0) return
    allocate(ok(size(mesh%cell_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%cell_set_id, i, mesh%cell_set_name(i)%s, cid, cname)
    end do
    call check_sets(label // ': cell sets', mesh%cell_set_id, ok, cid, cname)
    deallocate(ok)
    allocate(ok(size(mesh%face_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%face_set_id, i, mesh%face_set_name(i)%s, fid, fname)
    end do
    call check_sets(label // ': face sets', mesh%face_set_id, ok, fid, fname)
    deallocate(ok)
    allocate(ok(size(mesh%node_set_name)))
    do i = 1, size(ok)
      ok(i) = name_ok(mesh%node_set_id, i, mesh%node_set_name(i)%s, nid, nname)
    end do
    call check_sets(label // ': node sets', mesh%node_set_id, ok, nid, nname)
  end subroutine

  subroutine set_axes(params)
    type(parameter_list), intent(inout) :: params
    type(parameter_list), pointer :: p
    p => params%sublist('x-axis')
    call p%set('coarse-grid', [0.0_r8, 1.0_r8])
    call p%set('intervals', [4])
    p => params%sublist('y-axis')
    call p%set('coarse-grid', [0.0_r8, 1.0_r8])
    call p%set('intervals', [3])
    p => params%sublist('z-axis')
    call p%set('coarse-grid', [0.0_r8, 1.0_r8])
    call p%set('intervals', [2])
  end subroutine

  subroutine test_internal
    type(parameter_list) :: p1, p2
    type(unstr_mesh), pointer :: um
    type(simpl_mesh), pointer :: sm
    integer :: stat, i
    logical :: pass
    character(:), allocatable :: errmsg
    call set_axes(p1)
    um => new_unstr_mesh(p1, stat, errmsg)
    call res(stat == 0, 'unstr internal: create')
    if (stat == 0) then
      pass = size(um%cell_set_name) == size(um%cell_set_id) .and. &
             size(um%face_set_name) == size(um%face_set_id) .and. &
             size(um%node_set_name) == size(um%node_set_id) .and. size(um%face_set_id) > 0
      if (pass) then
        do i = 1, size(um%cell_set_name)
          pass = pass .and. same(um%cell_set_name(i)%s, '')
        end do
        do i = 1, size(um%face_set_name)
          pass = pass .and. same(um%face_set_name(i)%s, '')
        end do
        do i = 1, size(um%node_set_name)
          pass = pass .and. same(um%node_set_name(i)%s, '')
        end do
      end if
      call res(pass, 'unstr internal: empty names')
    end if
    call set_axes(p2)
    sm => new_simpl_mesh(p2, stat, errmsg)
    call res(stat == 0, 'simpl internal: create')
    if (stat == 0) then
      pass = size(sm%cell_set_name) == size(sm%cell_set_id) .and. &
             size(sm%face_set_name) == size(sm%face_set_id) .and. &
             size(sm%node_set_name) == size(sm%node_set_id) .and. size(sm%face_set_id) > 0
      if (pass) then
        do i = 1, size(sm%cell_set_name)
          pass = pass .and. same(sm%cell_set_name(i)%s, '')
        end do
        do i = 1, size(sm%face_set_name)
          pass = pass .and. same(sm%face_set_name(i)%s, '')
        end do
        do i = 1, size(sm%node_set_name)
          pass = pass .and. same(sm%node_set_name(i)%s, '')
        end do
      end if
      call res(pass, 'simpl internal: empty names')
    end if
  end subroutine

end program
F90EOF

export OMPI_FC=gfortran-11
compile() {
  local p=$1
  mpifort -O0 -ffree-line-length-none -I"$MODDIR" -I"$TRUCHAS_TPL_DIR/lib" \
    -o "$TDIR/$p" "$TDIR/$p.F90" \
    -Wl,-rpath,"$B/src/truchas:$TRUCHAS_TPL_DIR/lib" -L"$B/src/truchas" -ltruchas \
    -L"$TRUCHAS_TPL_DIR/lib" -lpetaca > "$TDIR/$p.compile.log" 2>&1
}

MPIRUN="mpirun --oversubscribe"
$MPIRUN -n 1 true >/dev/null 2>&1 || MPIRUN="mpirun"

status=0
run_test() {
  local p=$1 np=$2
  echo "== $p (np=$np)"
  if ! compile "$p"; then
    head -40 "$TDIR/$p.compile.log"
    echo "VERIFY: $p failed to compile against the built library"
    status=1; return
  fi
  local rdir="$SCRATCH/run-$p-$np"; mkdir -p "$rdir"
  if ( cd "$rdir" && timeout 300 $MPIRUN -n "$np" "$TDIR/$p" "$MESHDIR" ) > "$rdir/out.log" 2>&1; then
    if grep -q "ALL PASSED" "$rdir/out.log"; then
      grep -c "^Passed:" "$rdir/out.log" | sed 's/^/  checks passed: /'
    else
      cat "$rdir/out.log" | tail -40; echo "VERIFY: $p did not report success"; status=1
    fi
  else
    grep -E "FAILED|rror" "$rdir/out.log" | head -40
    tail -15 "$rdir/out.log"
    echo "VERIFY: $p failed"; status=1
  fi
}

run_test exo_names_test 1
run_test bcast_char_test 4
run_test bcast_char_test 1
run_test dist_names_test 3
run_test dist_names_test 1

[[ $status -eq 0 ]] || fail "name import checks failed"

echo "== regression (names must not change results)"
/opt/truchas-tools/test-truchas.sh -R '^(broadcast|ds11|em1|vfrad1-tet|free-surf-flow-1)$' -N > "$SCRATCH/list.log" 2>&1 || true
n=$(grep -cE "Test +#" "$SCRATCH/list.log" || true)
[[ "$n" -ge 4 ]] || { cat "$SCRATCH/list.log"; fail "expected regression tests not found"; }
/opt/truchas-tools/test-truchas.sh -R '^(broadcast|ds11|em1|vfrad1-tet|free-surf-flow-1)$' > "$SCRATCH/ctest.log" 2>&1 \
  || { tail -60 "$SCRATCH/ctest.log"; fail "regression tests failed"; }
grep -E "tests passed" "$SCRATCH/ctest.log"

echo PASS
exit 0
