#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

FC=gfortran-11
command -v $FC >/dev/null 2>&1 || FC=gfortran
UTIL="$SRC/src/truchas/utilities"
GEOM="$SRC/src/truchas/distributed_mesh/cell_geometry.F90"
PYOUT="$SRC/src/python/Truchas/output.py.in"
PYERR="$SRC/src/python/Truchas/error.py.in"
[[ -f $GEOM && -f $UTIL/kinds.F90 && -f $PYOUT ]] || fail "source files missing"

cd "$SCRATCH"
cp "$GEOM" cell_geometry.F90
$FC -c -cpp -I"$UTIL" "$UTIL/kinds.F90" -o kinds.o || fail "kinds compile"
$FC -c -cpp -I"$UTIL" -I"$(dirname "$GEOM")" cell_geometry.F90 -o cell_geometry.o || fail "cell_geometry.F90 does not compile"

cat > drv_vol.f90 <<'EOF'
program drv_vol
  use kinds
  use cell_geometry
  implicit none
  integer :: n, ios
  real(r8), allocatable :: x(:,:)
  do
    read(*,*,iostat=ios) n
    if (ios /= 0) exit
    allocate(x(3,n))
    read(*,*) x
    write(*,'(es25.16)') cell_volume(x)
    deallocate(x)
  end do
end program
EOF
cat > drv_ctr.f90 <<'EOF'
program drv_ctr
  use kinds
  use cell_geometry
  implicit none
  integer :: n, ios
  real(r8), allocatable :: x(:,:)
  real(r8) :: c(3)
  do
    read(*,*,iostat=ios) n
    if (ios /= 0) exit
    allocate(x(3,n))
    read(*,*) x
    c = cell_center(x)
    write(*,'(3es25.16)') c
    deallocate(x)
  end do
end program
EOF
$FC drv_vol.f90 cell_geometry.o kinds.o -o drv_vol || fail "volume driver link"

cat > cases.py <<'EOF'
import numpy as np, sys
FACES={4:[(1,2,4),(2,3,4),(1,4,3),(1,3,2)],
       5:[(1,2,5),(2,3,5),(3,4,5),(4,1,5),(1,4,3,2)],
       6:[(1,3,2),(4,5,6),(1,2,5,4),(2,3,6,5),(3,1,4,6)],
       8:[(1,2,6,5),(2,3,7,6),(3,4,8,7),(4,1,5,8),(1,4,3,2),(5,6,7,8)]}
REF={4:[[0,0,0],[1,0,0],[0,1,0],[0,0,1]],
     5:[[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0.5,0.5,1]],
     6:[[0,0,0],[1,0,0],[0,1,0],[0,0,1],[1,0,1],[0,1,1]],
     8:[[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0,0,1],[1,0,1],[1,1,1],[0,1,1]]}
def ref(n): return np.array(REF[n],float).T
def bilinear_vol(x):
    n=x.shape[1]; g,w=np.polynomial.legendre.leggauss(4); g=(g+1)/2; w=w/2
    o=x.mean(axis=1); V=0.0
    for f in FACES[n]:
        P=[x[:,i-1]-o for i in f]
        if len(P)==3:
            V+=np.dot(P[0],np.cross(P[1],P[2]))/6; continue
        for s,ws in zip(g,w):
            for t,wt in zip(g,w):
                X=(1-s)*(1-t)*P[0]+s*(1-t)*P[1]+s*t*P[2]+(1-s)*t*P[3]
                Xs=(1-t)*(P[1]-P[0])+t*(P[2]-P[3]); Xt=(1-s)*(P[3]-P[0])+s*(P[2]-P[1])
                V+=ws*wt*np.dot(X,np.cross(Xs,Xt))/3
    return V
def poly_centroid(x):
    # exact for planar faces: fan-triangulate faces, cone to interior point
    n=x.shape[1]; o=x.mean(axis=1); V=0.0; M=np.zeros(3)
    for f in FACES[n]:
        P=[x[:,i-1]-o for i in f]
        for k in range(1,len(P)-1):
            a,b,c=P[0],P[k],P[k+1]
            v=np.dot(a,np.cross(b,c))/6
            V+=v; M+=v*(a+b+c)/4
    return M/V+o, V
rng=np.random.default_rng(20150629)
def rand_affine():
    while True:
        A=np.eye(3)+0.5*(rng.random((3,3))-0.5)
        if np.linalg.det(A)>0.3: return A*rng.uniform(0.5,3.0), rng.uniform(-5,5,3)
def frustum(n):
    x=ref(n).copy(); s=rng.uniform(0.3,0.9)
    if n==6:
        cb=x[:,:3].mean(axis=1); x[:,3:]=(x[:,:3]-cb[:,None])*s+cb[:,None]+np.array([0,0,1.0])[:,None]
    elif n==8:
        cb=x[:,:4].mean(axis=1); x[:,4:]=(x[:,:4]-cb[:,None])*s+cb[:,None]+np.array([0,0,1.0])[:,None]
    elif n==5:
        x[:,4]+=np.array([rng.uniform(-0.6,0.6),rng.uniform(-0.6,0.6),0])
    return x
def mapped(x):
    A,b=rand_affine(); return A@x+b[:,None]
mode=sys.argv[1]
cases=[]
if mode=='vol':
    for n in (6,4,5,8):
        cases.append(ref(n))
        for k in range(4): cases.append(mapped(ref(n)))
        for k in range(4): cases.append(mapped(frustum(n)))
        if n!=4:
            for k in range(6):
                cases.append(mapped(ref(n)+0.25*(rng.random((3,n))-0.5)))
    exp=[bilinear_vol(x) for x in cases]
else:
    for n in (6,4,5,8):
        cases.append(ref(n))
        for k in range(4): cases.append(mapped(ref(n)))
        for k in range(4): cases.append(mapped(frustum(n)))
    exp=[poly_centroid(x)[0] for x in cases]
with open(mode+'.in','w') as f:
    for x in cases:
        f.write('%d\n'%x.shape[1])
        f.write(' '.join('%.17e'%v for v in x.T.ravel())+'\n')
np.save(mode+'_exp.npy',np.array(exp,dtype=object),allow_pickle=True)
with open(mode+'_n.txt','w') as f: f.write(' '.join(str(x.shape[1]) for x in cases))
with open(mode+'_scale.txt','w') as f: f.write(' '.join(repr(float(np.ptp(x))) for x in cases))
EOF
cat > compare.py <<'EOF'
import numpy as np, sys
mode=sys.argv[1]
exp=np.load(mode+'_exp.npy',allow_pickle=True)
ns=[int(v) for v in open(mode+'_n.txt').read().split()]
sc=[float(v) for v in open(mode+'_scale.txt').read().split()]
lines=[l for l in open(mode+'.out').read().splitlines() if l.strip()]
if len(lines)!=len(exp):
    print('wrong number of outputs'); sys.exit(1)
bad=0
for i,(e,l) in enumerate(zip(exp,lines)):
    try: got=np.array([float(v) for v in l.split()])
    except ValueError: got=np.array([np.nan])
    e=np.atleast_1d(np.array(e,float))
    if got.shape!=e.shape or not np.all(np.isfinite(got)):
        print('case %d (n=%d): bad output %r'%(i,ns[i],l)); bad+=1; continue
    tol=1e-10*max(1.0,np.max(np.abs(e)),sc[i]**(3 if mode=='vol' else 1))
    if np.max(np.abs(got-e))>tol:
        print('case %d (n=%d): expected %s got %s'%(i,ns[i],e,got)); bad+=1
print('%s: %d/%d cases wrong'%(mode,bad,len(exp)))
sys.exit(1 if bad else 0)
EOF

python3 cases.py vol || fail "case generation"
./drv_vol < vol.in > vol.out || fail "volume driver run"
python3 compare.py vol || fail "cell_volume incorrect"

$FC drv_ctr.f90 cell_geometry.o kinds.o -o drv_ctr || fail "cell_center not available as public function of cell_geometry"
python3 cases.py ctr || fail "case generation"
./drv_ctr < ctr.in > ctr.out || fail "center driver run"
python3 compare.py ctr || fail "cell_center incorrect"

# Python TruchasMesh.centroids check
mkdir -p pkg/Truchas stub
python3 - "$PYOUT" "$PYERR" <<'EOF' || fail "could not prepare python module"
import sys
open('pkg/Truchas/output.py','w').write(open(sys.argv[1]).read().expandtabs(8))
open('pkg/Truchas/error.py','w').write(open(sys.argv[2]).read().expandtabs(8))
open('pkg/Truchas/__init__.py','w').write('')
open('stub/Danu.py','w').write('')
EOF
python3 -m lib2to3 -w -n pkg/Truchas/output.py pkg/Truchas/error.py >/dev/null 2>&1 || true
cat > pycheck.py <<'EOF'
import numpy as np, sys
import Truchas.output as o
rng=np.random.default_rng(7)
nn=40
coords=rng.uniform(-2,2,(nn,3))
rows=[]; expect=[]
def add(nodes, row):
    rows.append(row); expect.append(coords[np.array(nodes)-1].mean(axis=0))
perm=rng.permutation(np.arange(1,nn+1))
it=iter(perm)
def take(k): return [int(next(it)) for _ in range(k)]
t=take(4); add(t,[t[0],t[0],t[1],t[2],t[3],t[3],t[3],t[3]])
p=take(5); add(p,p+[p[4]]*3)
w=take(6); add(w,w[:6]+[w[5],w[4]])
h=take(8); add(h,h)
w=take(6); add(w,w[:6]+[w[5],w[4]])
h=take(8); add(h,h)
connect=np.array(rows,dtype=np.int32)
class DM:
    def read_coordinates(self,d,n): return coords[:n,d].copy()
    def read_connectivity(self): return connect
    def coordinates(self): return coords.copy()
    def nelem(self): return len(rows)
m=o.TruchasMesh.__new__(o.TruchasMesh)
m.danu_mesh=DM(); m.nnodes=nn; m.dim=3; m.ncells=len(rows); m.elem_order=8
c=np.asarray(m.centroids())
err=np.max(np.abs(c-np.array(expect)))
print('python centroid max err', err)
sys.exit(0 if err<1e-12 else 1)
EOF
PYTHONPATH="$SCRATCH/pkg:$SCRATCH/stub" python3 pycheck.py || fail "TruchasMesh.centroids incorrect"

echo PASS
