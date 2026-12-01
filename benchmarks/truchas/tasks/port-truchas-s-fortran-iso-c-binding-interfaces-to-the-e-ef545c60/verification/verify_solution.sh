#!/bin/bash
# Hidden verifier: Truchas ExodusII 8.x API port.
set -euo pipefail

SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TPL_REAL="${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}"
[[ -d $TPL_REAL ]] || TPL_REAL=/opt/truchas-tpl

fail() { echo "verify: $*"; echo FAIL; exit 1; }

# ---------------------------------------------------------------------------
# 1. TPL overlay (works around container TPL quirks unrelated to the task:
#    HDF5 installed as libtruchas-hdf5*, no Chaco library present).
# ---------------------------------------------------------------------------
OV="$SCRATCH/tpl"
mkdir -p "$OV/lib"
for f in "$TPL_REAL"/*; do
  [[ $(basename "$f") == lib ]] && continue
  ln -s "$f" "$OV/"
done
for f in "$TPL_REAL"/lib/*; do ln -s "$f" "$OV/lib/"; done
[[ -e $OV/lib/libhdf5.so ]] || ln -s "$TPL_REAL/lib/libtruchas-hdf5.so" "$OV/lib/libhdf5.so"
[[ -e $OV/lib/libhdf5_hl.so ]] || ln -s "$TPL_REAL/lib/libtruchas-hdf5_hl.so" "$OV/lib/libhdf5_hl.so"
if [[ ! -e $OV/lib/libchaco.so ]]; then
  printf 'int interface(void){return 0;}\n' > "$SCRATCH/chaco_stub.c"
  gcc-11 -shared -fPIC -o "$OV/lib/libchaco.so" "$SCRATCH/chaco_stub.c"
fi

# ---------------------------------------------------------------------------
# 2. Configure Truchas against the installed ExodusII 8.x
# ---------------------------------------------------------------------------
export TRUCHAS_SOURCE_DIR="$SRC"
export TRUCHAS_BUILD_DIR="$SCRATCH/build"
export TRUCHAS_INSTALL_DIR="$SCRATCH/install"
export TRUCHAS_TPL_DIR="$OV"

echo "== configure"
if ! /opt/truchas-tools/configure-truchas.sh Release > "$SCRATCH/configure.log" 2>&1; then
  tail -40 "$SCRATCH/configure.log"
  fail "Truchas configure failed"
fi
echo "configure OK"

# ---------------------------------------------------------------------------
# 3. Build the exodus subsystem objects through the real CMake build
# ---------------------------------------------------------------------------
echo "== build exodus objects"
mapfile -t ALLOBJ < <(ninja -C "$TRUCHAS_BUILD_DIR" -t targets all 2>/dev/null \
  | sed -n 's#^\(src/truchas/CMakeFiles/truchas.dir/\(exodus/[^:]*\|utilities/string_utilities\.F90\)\.o\):.*#\1#p' | sort -u)
OBJS=()
for o in "${ALLOBJ[@]}"; do
  case "$o" in
    */exodus_mesh_factory.F90.o|*/exodus_truchas_hack.F90.o|*/Test/*) continue ;;
  esac
  OBJS+=("$o")
done
(( ${#OBJS[@]} >= 5 )) || fail "could not locate exodus object targets"
if ! /opt/truchas-tools/build-truchas.sh --target "${OBJS[@]}" > "$SCRATCH/build.log" 2>&1; then
  grep -A15 '^FAILED' "$SCRATCH/build.log" | head -60 || true
  fail "exodus subsystem failed to compile"
fi
MODDIR="$TRUCHAS_BUILD_DIR/modules"
[[ -f $MODDIR/exodus_mesh_io.mod ]] || MODDIR=$(dirname "$(find "$TRUCHAS_BUILD_DIR" -name exodus_mesh_io.mod | head -1)")
LINKOBJ=()
for o in "${OBJS[@]}"; do LINKOBJ+=("$TRUCHAS_BUILD_DIR/$o"); done

# ---------------------------------------------------------------------------
# 4. Test helpers
# ---------------------------------------------------------------------------
W="$SCRATCH/work"; mkdir -p "$W"; cd "$W"

cat > gen.c <<'EOF'
/* Generate a small structured hex Exodus mesh. argv[2] = sign for elem block IDs */
#include <stdio.h>
#include <stdlib.h>
#include <exodusII.h>
#define NX 4
#define NY 3
#define NZ 2
static int nid(int i,int j,int k){return 1+i+(NX+1)*(j+(NY+1)*k);}
int main(int argc,char**argv){
  int sign=atoi(argv[2]); int cws=8,iows=8;
  int id=ex_create(argv[1],EX_CLOBBER,&cws,&iows); if(id<0) return 1;
  int nn=(NX+1)*(NY+1)*(NZ+1), ne=NX*NY*NZ;
  if(ex_put_init(id,"verify mesh",3,nn,ne,2,2,2)) return 2;
  double *x=malloc(sizeof(double)*nn),*y=malloc(sizeof(double)*nn),*z=malloc(sizeof(double)*nn);
  for(int k=0;k<=NZ;k++)for(int j=0;j<=NY;j++)for(int i=0;i<=NX;i++){
    int n=nid(i,j,k)-1; x[n]=0.5*i+0.01*j; y[n]=0.25*j-0.02*k; z[n]=0.3*k+0.001*i;}
  if(ex_put_coord(id,x,y,z)) return 3;
  int bid[2]={11*sign,12*sign}; int nb[2]={0,0}; int *conn[2];
  for(int b=0;b<2;b++) conn[b]=malloc(sizeof(int)*8*ne);
  int gelem[2][NX*NY*NZ]; int map[NX][NY][NZ];
  for(int b=0;b<2;b++) for(int k=0;k<NZ;k++)for(int j=0;j<NY;j++)for(int i=0;i<NX;i++){
    if((i<2)!=(b==0)) continue;
    int *c=conn[b]+8*nb[b];
    c[0]=nid(i,j,k);c[1]=nid(i+1,j,k);c[2]=nid(i+1,j+1,k);c[3]=nid(i,j+1,k);
    c[4]=nid(i,j,k+1);c[5]=nid(i+1,j,k+1);c[6]=nid(i+1,j+1,k+1);c[7]=nid(i,j+1,k+1);
    gelem[b][nb[b]]=0; map[i][j][k]=b*1000+nb[b]; nb[b]++;}
  for(int b=0;b<2;b++){
    if(ex_put_block(id,EX_ELEM_BLOCK,bid[b],"HEX8",nb[b],8,0,0,0)) return 4;
    if(ex_put_conn(id,EX_ELEM_BLOCK,bid[b],conn[b],NULL,NULL)) return 5;}
  /* global element number */
  #define GE(i,j,k) ((map[i][j][k]>=1000)? nb[0]+map[i][j][k]-1000+1 : map[i][j][k]+1)
  int ns1[64],n1=0; for(int k=0;k<=NZ;k++)for(int j=0;j<=NY;j++) ns1[n1++]=nid(0,j,k);
  int ns2[3]={nid(NX,NY,NZ),nid(NX,0,0),nid(2,1,1)};
  if(ex_put_set_param(id,EX_NODE_SET,31,n1,0)||ex_put_set(id,EX_NODE_SET,31,ns1,NULL)) return 6;
  if(ex_put_set_param(id,EX_NODE_SET,42,3,0)||ex_put_set(id,EX_NODE_SET,42,ns2,NULL)) return 7;
  int se1[64],sf1[64],m1=0; for(int k=0;k<NZ;k++)for(int j=0;j<NY;j++){se1[m1]=GE(0,j,k);sf1[m1++]=4;}
  int se2[64],sf2[64],m2=0; for(int j=0;j<NY;j++)for(int i=0;i<NX;i++){se2[m2]=GE(i,j,NZ-1);sf2[m2++]=6;}
  if(ex_put_set_param(id,EX_SIDE_SET,21,m1,0)||ex_put_set(id,EX_SIDE_SET,21,se1,sf1)) return 8;
  if(ex_put_set_param(id,EX_SIDE_SET,7,m2,0)||ex_put_set(id,EX_SIDE_SET,7,se2,sf2)) return 9;
  ex_close(id); return 0;}
EOF

cat > dump.c <<'EOF'
/* Canonical dump of an Exodus file using the native C API (64-bit IDs). */
#include <stdio.h>
#include <stdlib.h>
#include <exodusII.h>
int main(int argc,char**argv){
  int cws=8,iows=0; float ver;
  if(argc>2){ /* print header constants */
    printf("CONST %d %d %d %d %d %d %d %d %d %d\n",EX_READ,EX_WRITE,EX_NOCLOBBER,EX_CLOBBER,
      EX_NORMAL_MODEL,EX_LARGE_MODEL,EX_NETCDF4,EX_NOSHARE,EX_SHARE,EX_NOCLASSIC); return 0;}
  int id=ex_open(argv[1],EX_READ,&cws,&iows,&ver); if(id<0){printf("OPENFAIL\n");return 1;}
  ex_set_int64_status(id,EX_IDS_INT64_API);
  ex_init_params p; if(ex_get_init_ext(id,&p)) return 2;
  printf("SIZES %lld %lld %lld %lld %lld %lld\n",(long long)p.num_dim,(long long)p.num_nodes,
    (long long)p.num_elem,(long long)p.num_elem_blk,(long long)p.num_node_sets,(long long)p.num_side_sets);
  int64_t ids[256];
  ex_get_ids(id,EX_ELEM_BLOCK,ids);
  for(int b=0;b<p.num_elem_blk;b++){char t[64];int ne,npe,ned,nfa,na;
    if(ex_get_block(id,EX_ELEM_BLOCK,ids[b],t,&ne,&npe,&ned,&nfa,&na)) return 3;
    int *c=malloc(sizeof(int)*(ne*npe+1)); long long s=0,w=0;
    if(ex_get_conn(id,EX_ELEM_BLOCK,ids[b],c,NULL,NULL)) return 4;
    for(int k=0;k<ne*npe;k++){s+=c[k];w+=(long long)c[k]*(k+1);}
    printf("EBLK %lld %d %d %lld %lld %.3s\n",(long long)ids[b],ne,npe,s,w,t);free(c);}
  ex_get_ids(id,EX_NODE_SET,ids);
  for(int b=0;b<p.num_node_sets;b++){int n,nd;
    if(ex_get_set_param(id,EX_NODE_SET,ids[b],&n,&nd)) return 5;
    int *l=malloc(sizeof(int)*(n+1)); long long s=0,w=0;
    if(ex_get_set(id,EX_NODE_SET,ids[b],l,NULL)) return 6;
    for(int k=0;k<n;k++){s+=l[k];w+=(long long)l[k]*(k+1);}
    printf("NSET %lld %d %lld %lld\n",(long long)ids[b],n,s,w);free(l);}
  ex_get_ids(id,EX_SIDE_SET,ids);
  for(int b=0;b<p.num_side_sets;b++){int n,nd;
    if(ex_get_set_param(id,EX_SIDE_SET,ids[b],&n,&nd)) return 7;
    int *e=malloc(sizeof(int)*(n+1)),*f=malloc(sizeof(int)*(n+1)); long long se=0,sf=0;
    if(ex_get_set(id,EX_SIDE_SET,ids[b],e,f)) return 8;
    for(int k=0;k<n;k++){se+=(long long)e[k]*(k+1);sf+=(long long)f[k]*(k+1);}
    printf("SSET %lld %d %lld %lld\n",(long long)ids[b],n,se,sf);free(e);free(f);}
  int nn=p.num_nodes; double *x=malloc(8*nn),*y=malloc(8*nn),*z=malloc(8*nn);
  if(ex_get_coord(id,x,y,z)) return 9;
  double sx=0,sy=0,sz=0; for(int k=0;k<nn;k++){sx+=x[k]*(k+1);sy+=y[k]*(k+1);sz+=z[k]*(k+1);}
  printf("COORD %.8e %.8e %.8e\n",sx,sy,sz);
  ex_close(id); return 0;}
EOF

cat > harness.F90 <<'EOF'
program harness
  use exodus_mesh_type
  use exodus_mesh_io
  use exodus_c_binding
  use,intrinsic :: iso_fortran_env, only: real64, int64
  implicit none
  character(len=1024) :: cmd, a1, a2
  type(exodus_mesh) :: mesh
  integer :: status, n
  character(:), allocatable :: errmsg

  call get_command_argument(1, cmd)
  call get_command_argument(2, a1)
  call get_command_argument(3, a2)

  select case (trim(cmd))
  case ('const')
    print '(a,10(1x,i0))', 'CONST', EX_READ, EX_WRITE, EX_NOCLOBBER, EX_CLOBBER, &
        EX_NORMAL_MODEL, EX_LARGE_MODEL, EX_NETCDF4, EX_NOSHARE, EX_SHARE, EX_NOCLASSIC
  case ('dump')
    call read_exodus_mesh(trim(a1), mesh, status, errmsg)
    if (status /= 0) then
      print '(a)', 'READFAIL'
      if (allocated(errmsg)) print '(a)', errmsg
      stop 1
    end if
    call dump(mesh)
  case ('copy', 'neg')
    call read_exodus_mesh(trim(a1), mesh, status, errmsg)
    if (status /= 0) then
      print '(a)', 'READFAIL'
      if (allocated(errmsg)) print '(a)', errmsg
      stop 1
    end if
    if (trim(cmd) == 'neg') then
      do n = 1, mesh%num_eblk
        mesh%eblk(n)%id = -mesh%eblk(n)%id
      end do
    end if
    call write_exodus_mesh(trim(a2), mesh, 'verify', '1', status, errmsg)
    if (status /= 0) then
      print '(a)', 'WRITEFAIL'
      if (allocated(errmsg)) print '(a)', errmsg
      stop 2
    end if
    print '(a)', 'WRITEOK'
  end select

contains

  subroutine dump(m)
    type(exodus_mesh), intent(in) :: m
    integer :: b, k, d
    integer(int64) :: s, w, se, sf
    real(real64) :: c(3)
    print '(a,6(1x,i0))', 'SIZES', m%num_dim, m%num_node, m%num_elem, m%num_eblk, m%num_nset, m%num_sset
    do b = 1, m%num_eblk
      s = 0; w = 0
      do k = 1, size(m%eblk(b)%connect)
        s = s + m%eblk(b)%connect(mod(k-1,m%eblk(b)%num_nodes_per_elem)+1, (k-1)/m%eblk(b)%num_nodes_per_elem+1)
        w = w + int(m%eblk(b)%connect(mod(k-1,m%eblk(b)%num_nodes_per_elem)+1, &
                    (k-1)/m%eblk(b)%num_nodes_per_elem+1),int64)*k
      end do
      print '(a,1x,i0,1x,i0,1x,i0,1x,i0,1x,i0,1x,a)', 'EBLK', m%eblk(b)%id, m%eblk(b)%num_elem, &
          m%eblk(b)%num_nodes_per_elem, s, w, m%eblk(b)%elem_type(1:min(3,len(m%eblk(b)%elem_type)))
    end do
    do b = 1, m%num_nset
      s = 0; w = 0
      do k = 1, m%nset(b)%num_node
        s = s + m%nset(b)%node(k); w = w + int(m%nset(b)%node(k),int64)*k
      end do
      print '(a,1x,i0,1x,i0,1x,i0,1x,i0)', 'NSET', m%nset(b)%id, m%nset(b)%num_node, s, w
    end do
    do b = 1, m%num_sset
      se = 0; sf = 0
      do k = 1, m%sset(b)%num_side
        se = se + int(m%sset(b)%elem(k),int64)*k; sf = sf + int(m%sset(b)%face(k),int64)*k
      end do
      print '(a,1x,i0,1x,i0,1x,i0,1x,i0)', 'SSET', m%sset(b)%id, m%sset(b)%num_side, se, sf
    end do
    c = 0
    do d = 1, m%num_dim
      do k = 1, m%num_node
        c(d) = c(d) + m%coord(d,k)*k
      end do
    end do
    print '(a,3(1x,es15.8e2))', 'COORD', c
  end subroutine

end program
EOF

CFLAGS_EX=(-O0 -I"$TPL_REAL/include")
LDFLAGS_EX=(-L"$TPL_REAL/lib" -lexodus -Wl,-rpath,"$TPL_REAL/lib")
OMPI_CC=gcc-11 mpicc "${CFLAGS_EX[@]}" gen.c -o gen "${LDFLAGS_EX[@]}" || fail "helper build (gen) failed"
OMPI_CC=gcc-11 mpicc "${CFLAGS_EX[@]}" dump.c -o cdump "${LDFLAGS_EX[@]}" || fail "helper build (dump) failed"

echo "== build harness"
if ! gfortran-11 -O0 -ffree-line-length-none -I"$MODDIR" harness.F90 "${LINKOBJ[@]}" \
      -o harness "${LDFLAGS_EX[@]}" > harness_build.log 2>&1; then
  cat harness_build.log | head -40
  fail "test harness failed to compile/link against the exodus modules"
fi

# normalize: printf the C dump coords the same way Fortran does (es15.8e2 vs %.8e)
norm() { sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | python3 -c '
import sys
for line in sys.stdin:
    t = line.split()
    if not t: continue
    if t[0] == "COORD":
        t = ["COORD"] + ["%.7e" % float(v.replace("D","E")) for v in t[1:]]
    print(" ".join(t))'; }

cdump() { ./cdump "$1" | norm; }
fdump() { ./harness dump "$1" 2>/dev/null | grep -E '^(SIZES|EBLK|NSET|SSET|COORD|READFAIL)' | norm; }

check_eq() { # label expected actual
  if [[ "$2" != "$3" ]]; then
    echo "--- expected ($1)"; echo "$2"; echo "--- got"; echo "$3"
    fail "mismatch: $1"
  fi
  echo "ok: $1"
}

./gen pos.exo 1 || fail "gen pos"
./gen neg.exo -1 || fail "gen neg"
REF_POS=$(cdump pos.exo)
REF_NEG=$(cdump neg.exo)
echo "$REF_NEG" | grep -q '^EBLK -11 ' || fail "internal: negative-ID reference mesh not generated"

# A: EX_* constants match exodusII.h
check_eq "EX_* mode constants" "$(./cdump x const)" "$(./harness const 2>/dev/null | grep '^CONST' | norm)"

# B: reading a positive-ID mesh
check_eq "read positive-ID mesh" "$REF_POS" "$(fdump pos.exo)"

# C: reading a mesh with negative element block IDs
check_eq "read negative-block-ID mesh" "$REF_NEG" "$(fdump neg.exo)"

# D: write a new file and verify with the C library
./harness copy pos.exo out1.exo > w1.log 2>&1 || { cat w1.log; fail "write_exodus_mesh to new file failed"; }
check_eq "write new file (C readback)" "$REF_POS" "$(cdump out1.exo)"

# E: overwrite an existing file (must clobber)
./harness neg pos.exo out1.exo > w2.log 2>&1 || { cat w2.log; fail "write_exodus_mesh over existing file failed"; }
check_eq "overwrite existing file with negative block IDs (C readback)" "$REF_NEG" "$(cdump out1.exo)"
check_eq "re-read written negative-block-ID file" "$REF_NEG" "$(fdump out1.exo)"

# F: round trip of the negative mesh through Fortran read+write
./harness copy neg.exo out2.exo > w3.log 2>&1 || { cat w3.log; fail "write of negative-ID mesh failed"; }
check_eq "round-trip negative-block-ID mesh (C readback)" "$REF_NEG" "$(cdump out2.exo)"

echo PASS
