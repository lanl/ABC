#!/bin/bash
# Hidden verifier: Exodus node sets -> dist_mesh%node_set_mask
set -uo pipefail
W="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
if [ -d "$W/src/truchas/distributed_mesh" ]; then SRC="$W"
elif [ -d "$W/truchas/src/truchas/distributed_mesh" ]; then SRC="$W/truchas"
else echo "cannot locate Truchas source under $W"; echo FAIL; exit 1; fi
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
H="$SCRATCH/harness"; mkdir -p "$H"
NCGEN=/opt/truchas-tpl/bin/ncgen
fail(){ echo "CHECK FAILED: $*"; echo FAIL; exit 1; }

cat > "$H/template.cdl" <<'EOF_HARNESS'
netcdf mesh {
dimensions:
	len_string = 33 ;
	len_line = 81 ;
	four = 4 ;
	time_step = UNLIMITED ; // (0 currently)
	num_dim = 3 ;
	num_nodes = 45 ;
	num_elem = 16 ;
	num_el_blk = 2 ;
	num_el_in_blk1 = 8 ;
	num_nod_per_el1 = 8 ;
	num_el_in_blk2 = 8 ;
	num_nod_per_el2 = 8 ;
@NSDIMS@
	num_side_sets = 3 ;
	num_side_ss1 = 20 ;
	num_df_ss1 = 80 ;
	num_side_ss2 = 20 ;
	num_df_ss2 = 80 ;
	num_side_ss3 = 8 ;
	num_df_ss3 = 32 ;
	num_qa_rec = 1 ;
variables:
	double time_whole(time_step) ;
	int eb_status(num_el_blk) ;
	int eb_prop1(num_el_blk) ;
		eb_prop1:name = "ID" ;
	int connect1(num_el_in_blk1, num_nod_per_el1) ;
		connect1:elem_type = "HEX8" ;
	int connect2(num_el_in_blk2, num_nod_per_el2) ;
		connect2:elem_type = "HEX8" ;
@NSVARS@
	int ss_status(num_side_sets) ;
	int ss_prop1(num_side_sets) ;
		ss_prop1:name = "ID" ;
	int elem_ss1(num_side_ss1) ;
	int side_ss1(num_side_ss1) ;
	double dist_fact_ss1(num_df_ss1) ;
	int elem_ss2(num_side_ss2) ;
	int side_ss2(num_side_ss2) ;
	double dist_fact_ss2(num_df_ss2) ;
	int elem_ss3(num_side_ss3) ;
	int side_ss3(num_side_ss3) ;
	double dist_fact_ss3(num_df_ss3) ;
	double coord(num_dim, num_nodes) ;
	char qa_records(num_qa_rec, four, len_string) ;
	char coor_names(num_dim, len_string) ;
	int elem_map(num_elem) ;
	int elem_num_map(num_elem) ;
	int node_num_map(num_nodes) ;

// global attributes:
		:api_version = 4.01f ;
		:version = 3.01f ;
		:floating_point_word_size = 8 ;
		:file_size = 0 ;
		:title = "cubit(cubit9-hex-mesh.exo): 07/09/2004: 12:26:22" ;
data:

 eb_status = 1, 1 ;

 eb_prop1 = 11, 12 ;

 connect1 =
  32, 43, 44, 33, 11, 12, 27, 24,
  43, 39, 41, 44, 12, 10, 17, 27,
  33, 44, 37, 29, 24, 27, 21, 20,
  44, 41, 35, 37, 27, 17, 16, 21,
  30, 42, 45, 31, 32, 43, 44, 33,
  42, 38, 40, 45, 43, 39, 41, 44,
  31, 45, 36, 28, 33, 44, 37, 29,
  45, 40, 34, 36, 44, 41, 35, 37 ;

 connect2 =
  14, 15, 26, 25, 1, 3, 9, 8,
  15, 13, 19, 26, 3, 2, 5, 9,
  25, 26, 23, 22, 8, 9, 7, 6,
  26, 19, 18, 23, 9, 5, 4, 7,
  11, 12, 27, 24, 14, 15, 26, 25,
  12, 10, 17, 27, 15, 13, 19, 26,
  24, 27, 21, 20, 25, 26, 23, 22,
  27, 17, 16, 21, 26, 19, 18, 23 ;

@NSDATA@






 ss_status = 1, 1, 1 ;

 ss_prop1 = 21, 22, 23 ;

 elem_ss1 = 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 5, 6, 6, 6, 7, 7, 7, 8, 8, 8 ;

 side_ss1 = 1, 4, 1, 2, 4, 3, 2, 3, 1, 5, 4, 1, 5, 2, 5, 4, 3, 5, 2, 3 ;

 dist_fact_ss1 = 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 ;

 elem_ss2 = 9, 9, 9, 10, 10, 10, 11, 11, 11, 12, 12, 12, 13, 13, 14, 14, 15, 
    15, 16, 16 ;

 side_ss2 = 1, 4, 6, 1, 2, 6, 4, 3, 6, 2, 3, 6, 1, 4, 1, 2, 4, 3, 2, 3 ;

 dist_fact_ss2 = 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 ;

 elem_ss3 = 1, 2, 3, 4, 13, 14, 15, 16 ;

 side_ss3 = 6, 6, 6, 6, 5, 5, 5, 5 ;

 dist_fact_ss3 = 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 ;

 coord =
  1, 1, 1, -1, 0, -1, -1, 0, 0, 1, 1, 1, 1, 1, 1, -1, 0, -1, 0, -1, -1, -1, 
    -1, 0, 0, 0, 0, -1, -1, 1, 0, 1, 0, -1, -1, -1, -1, 1, 1, 0, 0, 1, 1, 0, 0,
  2, -2, 0, -2, -2, 2, 0, 2, 0, -2, 2, 0, -2, 2, 0, -2, -2, -2, -2, 2, 0, 2, 
    0, 2, 2, 0, 0, 2, 2, 2, 2, 2, 2, -2, -2, 0, 0, -2, -2, -2, -2, 0, 0, 0, 0,
  -3, -3, -3, -3, -3, -3, -3, -3, -3, 0, 0, 0, -1.5, -1.5, -1.5, 0, 0, -1.5, 
    -1.5, 0, 0, -1.5, -1.5, 0, -1.5, -1.5, 0, 3, 1.5, 3, 3, 1.5, 1.5, 3, 1.5, 
    3, 1.5, 3, 1.5, 3, 1.5, 3, 1.5, 1.5, 3 ;

 qa_records =
  "CUBIT",
  "9.0",
  "07/09/2004",
  "12:26:22" ;

 coor_names =
  "x",
  "y",
  "z" ;

 elem_map = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 ;

 elem_num_map = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 ;

 node_num_map = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 
    18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 
    36, 37, 38, 39, 40, 41, 42, 43, 44, 45 ;
}

EOF_HARNESS
cat > "$H/exodus_stubs.f90" <<'EOF_HARNESS'
module exodus_mesh_writer
  implicit none
  private
  public :: write_exodus_mesh
contains
  subroutine write_exodus_mesh (path, mesh, creator, version, stat)
    use exodus_mesh_type
    character(*), intent(in) :: path
    type(exodus_mesh), intent(in) :: mesh
    character(*), intent(in) :: creator, version
    integer, intent(out), optional :: stat
    if (present(stat)) stat = 1
  end subroutine
end module exodus_mesh_writer

module exodus_truchas_hack
  implicit none
  private
  public :: read_exodus_mesh_size, read_exodus_side_sets
contains
  subroutine read_exodus_mesh_size (path, num_node, num_elem, stat)
    character(*), intent(in) :: path
    integer, intent(out) :: num_node, num_elem
    integer, intent(out), optional :: stat
    num_node = 0; num_elem = 0; if (present(stat)) stat = 1
  end subroutine
  subroutine read_exodus_side_sets (path, mesh_face_set_tot, status)
    character(*), intent(in) :: path
    integer, pointer :: mesh_face_set_tot(:,:,:)
    integer, intent(out) :: status
    status = 1
  end subroutine
end module exodus_truchas_hack

EOF_HARNESS
cat > "$H/netcdf_shim.f90" <<'EOF_HARNESS'
module netcdf
  use iso_c_binding
  implicit none
  private
  integer, parameter, public :: NF90_NOERR = 0, NF90_NOWRITE = 0, NF90_CLOBBER = 0
  integer, parameter, public :: NF90_GLOBAL = -1, NF90_UNLIMITED = 0
  integer, parameter, public :: NF90_CHAR = 2, NF90_INT = 4, NF90_DOUBLE = 6
  public :: nf90_open, nf90_close, nf90_inq_dimid, nf90_inquire_dimension
  public :: nf90_inq_varid, nf90_get_att, nf90_get_var, nf90_strerror
  interface
    integer(c_int) function nc_open(path, mode, ncid) bind(c)
      import; character(kind=c_char) :: path(*); integer(c_int), value :: mode; integer(c_int) :: ncid
    end function
    integer(c_int) function nc_close(ncid) bind(c)
      import; integer(c_int), value :: ncid
    end function
    integer(c_int) function nc_inq_dimid(ncid, name, dimid) bind(c)
      import; integer(c_int), value :: ncid; character(kind=c_char) :: name(*); integer(c_int) :: dimid
    end function
    integer(c_int) function nc_inq_dimlen(ncid, dimid, len) bind(c)
      import; integer(c_int), value :: ncid, dimid; integer(c_size_t) :: len
    end function
    integer(c_int) function nc_inq_varid(ncid, name, varid) bind(c)
      import; integer(c_int), value :: ncid; character(kind=c_char) :: name(*); integer(c_int) :: varid
    end function
    integer(c_int) function nc_get_att_int(ncid, varid, name, ip) bind(c)
      import; integer(c_int), value :: ncid, varid; character(kind=c_char) :: name(*); integer(c_int) :: ip(*)
    end function
    integer(c_int) function nc_get_att_text(ncid, varid, name, tp) bind(c)
      import; integer(c_int), value :: ncid, varid; character(kind=c_char) :: name(*); character(kind=c_char) :: tp(*)
    end function
    integer(c_int) function nc_inq_attlen(ncid, varid, name, len) bind(c)
      import; integer(c_int), value :: ncid, varid; character(kind=c_char) :: name(*); integer(c_size_t) :: len
    end function
    integer(c_int) function nc_get_var_int(ncid, varid, ip) bind(c)
      import; integer(c_int), value :: ncid, varid; integer(c_int) :: ip(*)
    end function
    integer(c_int) function nc_get_vara_double(ncid, varid, start, count, dp) bind(c)
      import; integer(c_int), value :: ncid, varid; integer(c_size_t) :: start(*), count(*); real(c_double) :: dp(*)
    end function
  end interface
  interface nf90_get_att
    module procedure get_att_int, get_att_text
  end interface
  interface nf90_get_var
    module procedure get_var_i1, get_var_i2, get_var_d1
  end interface
contains
  function cs(s) result(r)
    character(*), intent(in) :: s
    character(kind=c_char,len=len_trim(s)+1) :: r
    r = trim(s)//c_null_char
  end function
  integer function nf90_open(path, mode, ncid)
    character(*), intent(in) :: path; integer, intent(in) :: mode; integer, intent(out) :: ncid
    integer(c_int) :: id
    nf90_open = nc_open(cs(path), int(mode,c_int), id); ncid = id
  end function
  integer function nf90_close(ncid)
    integer, intent(in) :: ncid
    nf90_close = nc_close(int(ncid,c_int))
  end function
  integer function nf90_inq_dimid(ncid, name, dimid)
    integer, intent(in) :: ncid; character(*), intent(in) :: name; integer, intent(out) :: dimid
    integer(c_int) :: id
    nf90_inq_dimid = nc_inq_dimid(int(ncid,c_int), cs(name), id); dimid = id + 1
  end function
  integer function nf90_inquire_dimension(ncid, dimid, name, len)
    integer, intent(in) :: ncid, dimid; character(*), optional, intent(out) :: name
    integer, optional, intent(out) :: len
    integer(c_size_t) :: n
    nf90_inquire_dimension = nc_inq_dimlen(int(ncid,c_int), int(dimid-1,c_int), n)
    if (present(len)) len = int(n)
    if (present(name)) name = ''
  end function
  integer function nf90_inq_varid(ncid, name, varid)
    integer, intent(in) :: ncid; character(*), intent(in) :: name; integer, intent(out) :: varid
    integer(c_int) :: id
    nf90_inq_varid = nc_inq_varid(int(ncid,c_int), cs(name), id); varid = id + 1
  end function
  integer function vid(varid)
    integer, intent(in) :: varid
    if (varid == NF90_GLOBAL) then; vid = -1; else; vid = varid - 1; end if
  end function
  integer function get_att_int(ncid, varid, name, values)
    integer, intent(in) :: ncid, varid; character(*), intent(in) :: name; integer, intent(out) :: values
    integer(c_int) :: v(1)
    get_att_int = nc_get_att_int(int(ncid,c_int), int(vid(varid),c_int), cs(name), v); values = v(1)
  end function
  integer function get_att_text(ncid, varid, name, values)
    integer, intent(in) :: ncid, varid; character(*), intent(in) :: name; character(*), intent(out) :: values
    integer(c_size_t) :: n
    character(kind=c_char) :: buf(4096)
    integer :: i
    values = ''
    get_att_text = nc_inq_attlen(int(ncid,c_int), int(vid(varid),c_int), cs(name), n)
    if (get_att_text /= 0) return
    if (n > 4096) n = 4096
    get_att_text = nc_get_att_text(int(ncid,c_int), int(vid(varid),c_int), cs(name), buf)
    do i = 1, min(int(n), len(values))
      if (buf(i) == c_null_char) exit
      values(i:i) = buf(i)
    end do
  end function
  integer function get_var_i1(ncid, varid, values)
    integer, intent(in) :: ncid, varid; integer, intent(out) :: values(:)
    integer(c_int) :: buf(size(values))
    get_var_i1 = nc_get_var_int(int(ncid,c_int), int(varid-1,c_int), buf); values = buf
  end function
  integer function get_var_i2(ncid, varid, values)
    integer, intent(in) :: ncid, varid; integer, intent(out) :: values(:,:)
    integer(c_int) :: buf(size(values))
    get_var_i2 = nc_get_var_int(int(ncid,c_int), int(varid-1,c_int), buf)
    values = reshape(buf, shape(values))
  end function
  integer function get_var_d1(ncid, varid, values, start, count)
    integer, intent(in) :: ncid, varid; real(kind(1.0d0)), intent(out) :: values(:)
    integer, intent(in), optional :: start(:), count(:)
    integer(c_size_t) :: st(2), ct(2)
    real(c_double) :: buf(size(values))
    integer :: s(2)
    s = 1
    if (present(start)) s(:size(start)) = start
    st(1) = s(2) - 1; st(2) = s(1) - 1
    ct(1) = 1; ct(2) = size(values)
    get_var_d1 = nc_get_vara_double(int(ncid,c_int), int(varid-1,c_int), st, ct, buf); values = buf
  end function
  function nf90_strerror(status) result(msg)
    integer, intent(in) :: status
    character(len=80) :: msg
    write(msg,'(a,i0)') 'netcdf error ', status
  end function
end module netcdf


EOF_HARNESS
cat > "$H/deps2.py" <<'EOF_HARNESS'
import re,os,sys
root=sys.argv[1]; targets=sys.argv[2].split(','); skip=set(sys.argv[3].split(','))
defs={}; uses={}
for d,_,fs in os.walk(root):
  if '/Test' in d or '/test' in d: continue
  for f in fs:
    if not re.search(r'\.(F90|f90)$',f): continue
    p=os.path.join(d,f); t=open(p,errors='ignore').read()
    for m in re.finditer(r'^\s*module\s+(\w+)\s*$',t,re.M|re.I): defs.setdefault(m.group(1).lower(),[]).append(p)
    uses[p]=set(x.lower() for x in re.findall(r'^\s*use\s*(?:,\s*\w+\s*::)?\s*(\w+)',t,re.M|re.I))
seen=set(); files=[]; stack=[t.lower() for t in targets]
while stack:
  m=stack.pop()
  if m in seen or m in skip: continue
  seen.add(m)
  if m not in defs: print("MISSING",m,file=sys.stderr); continue
  p=defs[m][0]
  if p not in files: files.append(p)
  stack.extend(uses[p])
print("\n".join(files))

EOF_HARNESS
cat > "$H/chaco_stub.c" <<'EOF_HARNESS'
#include <stdio.h>
#include <stdlib.h>
void chaco_f90_wrapper2_(void){ fprintf(stderr,"chaco stub called\n"); exit(3); }
void chaco_f90_wrapper2(void){ chaco_f90_wrapper2_(); }
void make_directory_hier_c_(void){}
void make_directory_c_(void){}
void pgslib_get_vm_size_c_(int *v){*v=-1;}
void pgslib_get_process_id_c_(int *v){*v=0;}

EOF_HARNESS
cat > "$H/nsdrv.F90" <<'EOF_HARNESS'
program nsdrv
  use parallel_util_module, only: parallel_init
  use parallel_communication
  use pgslib_module, only: PGSLib_CL_MAX_TOKEN_LENGTH
  use mesh_importer
  use distributed_mesh
  use distributed_hex_mesh
  implicit none
  character(len=PGSLib_CL_MAX_TOKEN_LENGTH), pointer :: argv(:) => null()
  character(len=512) :: path
  type(external_mesh) :: xmesh
  type(dist_mesh) :: mesh
  integer :: j
  call parallel_init (argv)
  call init_parallel_communication ()
  call get_command_argument (1, path)
  call import_exodus_mesh (trim(path), xmesh)
  write(*,'(a)') 'IMPORTED'
  call create_dist_hex_mesh (mesh, xmesh)
  call destroy (xmesh)
  write(*,'(a,3(1x,i0))') 'SIZES', mesh%nnode, mesh%nnode_onP, size(mesh%node_set_mask)
  do j = 1, mesh%nnode
    write(*,'(a,2(1x,i0),3(1x,es22.14))') 'NODE', mesh%xnode(j), mesh%node_set_mask(j), mesh%x(:,j)
  end do
  write(*,'(a)') 'DONE'
end program nsdrv

EOF_HARNESS
cat > "$H/gen.py" <<'EOF_HARNESS'
import sys
tmpl=open(sys.argv[1]).read(); out=sys.argv[2]; spec=sys.argv[3]
sets=[]  # spec: "id:n1,n2;id:n3" or "" for none
if spec:
    for s in spec.split(';'):
        i,ns=s.split(':'); sets.append((int(i),[int(x) for x in ns.split(',')]))
if sets:
    dims="\tnum_node_sets = %d ;\n"%len(sets)+"".join("\tnum_nod_ns%d = %d ;\n"%(k+1,len(n)) for k,(i,n) in enumerate(sets))
    vars_="\tint ns_status(num_node_sets) ;\n\tint ns_prop1(num_node_sets) ;\n\t\tns_prop1:name = \"ID\" ;\n"+"".join("\tint node_ns%d(num_nod_ns%d) ;\n"%(k+1,k+1) for k in range(len(sets)))
    data=" ns_status = %s ;\n\n ns_prop1 = %s ;\n\n"%(", ".join("1" for _ in sets),", ".join(str(i) for i,_ in sets))+"".join(" node_ns%d = %s ;\n\n"%(k+1,", ".join(map(str,n))) for k,(i,n) in enumerate(sets))
else:
    dims=vars_=data=""
t=tmpl.replace("@NSDIMS@\n",dims).replace("@NSVARS@\n",vars_).replace("@NSDATA@\n",data)
open(out,'w').write(t)

EOF_HARNESS

cat > "$H/oracle.py" <<'EOF_HARNESS'
import sys, re
cdl, spec, outf = sys.argv[1], sys.argv[2], sys.argv[3]
t = open(cdl).read()
def arr(name):
    m = re.search(r'\n\s*' + name + r'\s*=\s*([^;]*);', t)
    return [int(x) for x in m.group(1).replace('\n', ' ').split(',')]
cells = []
for b in (1, 2):
    a = arr('connect%d' % b)
    cells += [a[i:i+8] for i in range(0, len(a), 8)]
FACES = [(0,1,5,4),(1,2,6,5),(2,3,7,6),(0,4,7,3),(0,3,2,1),(4,5,6,7)]
cnt = {}
for c in cells:
    for f in FACES:
        k = tuple(sorted(c[i] for i in f)); cnt[k] = cnt.get(k, 0) + 1
nnode = 45
exp = {n: 0 for n in range(1, nnode+1)}
for k, v in cnt.items():
    if v == 1:
        for n in k: exp[n] |= 1
sets = []
if spec:
    for s in spec.split(';'):
        i, ns = s.split(':'); sets.append([int(x) for x in ns.split(',')])
for k, ns in enumerate(sets, start=1):
    for n in ns: exp[n] |= (1 << k)
lines = open(outf).read().split('\n')
if 'DONE' not in [l.strip() for l in lines]:
    print('driver did not complete'); sys.exit(1)
got = {}
sz = None
for l in lines:
    p = l.split()
    if not p: continue
    if p[0] == 'SIZES': sz = [int(x) for x in p[1:4]]
    if p[0] == 'NODE':
        x, m = int(p[1]), int(p[2]) & 0xFFFFFFFF
        if x in got: print('duplicate external node', x); sys.exit(1)
        got[x] = m
if sz is None or sz[0] != nnode or sz[1] != nnode or sz[2] < nnode:
    print('bad sizes', sz); sys.exit(1)
if sorted(got) != list(range(1, nnode+1)):
    print('external node numbering incomplete'); sys.exit(1)
bad = [(n, got[n], exp[n]) for n in range(1, nnode+1) if got[n] != exp[n]]
if bad:
    for n, g, e in bad[:10]: print('node %d: mask %s expected %s' % (n, bin(g), bin(e)))
    sys.exit(1)
print('ok: %d node sets' % len(sets))
EOF_HARNESS

B="$SCRATCH/build"; mkdir -p "$B/pg" "$B/tr"; T="$SRC/src/truchas"
FF="-O0 -g -ffree-line-length-none -fallow-argument-mismatch -w"
(
set -e
cd "$B/pg"
cp -r "$SRC/src/packages/pgslib/src" pgsrc
find pgsrc -type f \( -name "*.F" -o -name "*.fpp" \) -exec sed -i 's#//#@@CAT@@#g' {} +
pp(){ cpp -ansi -DGNU_COMPILER "$@" 2>/dev/null | grep -v '^#' | grep -v '!!CPP!!' | sed 's#@@CAT@@#//#g'; }
for f in $(grep -oE "[a-z-]+/[A-Za-z_-]+\.F\b" pgsrc/interface/CMakeLists.txt); do b=$(basename $f .F); pp -Ipgsrc/interface/$(dirname $f) pgsrc/interface/$f > i_$b.f90; done
for f in gath-scatt/gs-f.F indexing/index-f.F io/input-f.F reductions/redux-f.F scans/scan-f.F utility/utility-f.F; do b=$(basename $f .F); pp -Ipgsrc/serial-src/scans pgsrc/serial-src/$f > s_$b.f90; done
pending=$(ls i_*.f90)
while :; do next=""; for f in $pending; do gfortran-11 -c $FF -ffree-form $f -o ${f%.f90}.o 2>/dev/null || next="$next $f"; done
  [ -z "$next" ] && break; [ "$next" == "$pending" ] && { echo "pgslib build failed: $next"; exit 1; }; pending=$next; done
for f in s_*.f90; do gfortran-11 -c $FF -ffree-form $f -o ${f%.f90}.o; done

cd "$B/tr"
FILES=$(python3 "$H/deps2.py" "$T" distributed_hex_mesh,mesh_importer,distributed_mesh,parallel_util_module netcdf,pgslib_module,exodus_mesh_writer,exodus_truchas_hack,iso_fortran_env,iso_c_binding,ieee_arithmetic,ieee_exceptions,ieee_features)
FILES="$FILES $T/utilities/f90_assert.F90 $H/exodus_stubs.f90"
TF="$FF -cpp -DUSE_PGSLIB -DGNU_COMPILER -DGNU_COMPILER_WORKAROUND -DLINUX -DM64 -DSUPPORTS_NEWUNIT -I$T/utilities -I$T/distributed_mesh -I$B/pg"
gfortran-11 -c $FF "$H/netcdf_shim.f90" -o shim.o
gcc -c "$H/chaco_stub.c" -o chaco_stub.o
pending="$FILES"
while :; do next=""; for f in $pending; do b=$(basename $f); gfortran-11 -c $TF -I. $f -o ${b%.*}.o 2>${b%.*}.err || next="$next $f"; done
  [ -z "$next" ] && break
  [ "$next" == "$pending" ] && { echo "Truchas sources failed to compile:"; for f in $next; do b=$(basename $f); echo "== $b"; head -15 ${b%.*}.err; done; exit 1; }
  pending=$next; done
gfortran-11 -c $TF -I. "$H/nsdrv.F90" -o nsdrv.o 2> nsdrv.err || { cat nsdrv.err | head -30; echo "test driver failed to compile against the tree"; exit 1; }
gfortran-11 -o nsdrv nsdrv.o $(ls *.o | grep -v '^nsdrv.o$') "$B"/pg/*.o -L/opt/truchas-tpl/lib -Wl,-rpath,/opt/truchas-tpl/lib -lnetcdf
) || fail "build"

DRV="$B/tr/nsdrv"
run_case(){ # name spec expect(ok|fatal)
  local name="$1" spec="$2" expect="$3"
  python3 "$H/gen.py" "$H/template.cdl" "$SCRATCH/$name.cdl" "$spec" || fail "gen $name"
  "$NCGEN" -o "$SCRATCH/$name.exo" "$SCRATCH/$name.cdl" || fail "ncgen $name"
  timeout 120 "$DRV" "$SCRATCH/$name.exo" > "$SCRATCH/$name.out" 2>&1
  if [ "$expect" = ok ]; then
    python3 "$H/oracle.py" "$SCRATCH/$name.cdl" "$spec" "$SCRATCH/$name.out" || { tail -5 "$SCRATCH/$name.out"; fail "case $name"; }
    echo "case $name: ok"
  else
    if grep -qx 'DONE' "$SCRATCH/$name.out"; then fail "case $name: expected a fatal error for too many node sets"; fi
    grep -qx 'IMPORTED' "$SCRATCH/$name.out" || true
    echo "case $name: fatal as required"
  fi
}

run_case cubit "31:1,3,2;32:16,18,4" ok
run_case mixed "7:44,27,1;100:1,2,45;3:26" ok
run_case none "" ok
run_case single "5:26,27,44,9,45" ok
S31=""; for k in $(seq 1 31); do n=$(( (k*7) % 45 + 1 )); [ $n -eq 27 ] && n=26; S31="$S31;$((1000-k)):27,$n"; done; S31="${S31#;}"
run_case max31 "$S31" ok
S32=""; for k in $(seq 1 32); do S32="$S32;$k:$k"; done; S32="${S32#;}"
run_case over32 "$S32" fatal

echo PASS
