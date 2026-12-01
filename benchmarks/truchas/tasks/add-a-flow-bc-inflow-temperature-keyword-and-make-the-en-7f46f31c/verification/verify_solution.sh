#!/bin/bash
# Hidden verifier: FLOW_BC inflow_temperature support in heat transport.
set -uo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*" >&2; echo FAIL; exit 1; }

mkdir -p "$SCRATCH/bin" "$SCRATCH/run"
cat > "$SCRATCH/bin/prepare.sh" <<'PREP_EOF'
#!/bin/bash
# Usage: prepare-build.sh SRC_TREE WORK_DIR
# Copies SRC_TREE to WORK_DIR/src, applies container-compatibility fixes
# (toolchain/TPL era mismatches only), configures into WORK_DIR/build and
# builds the truchas executable. Prints the executable path on the last line.
set -euo pipefail
SRC_IN="${1:?source tree}"
WORK="${2:?work dir}"
if [[ -f "$SRC_IN/CMakeLists.txt" && -d "$SRC_IN/src/truchas" ]]; then
  :
elif [[ -f "$SRC_IN/truchas/CMakeLists.txt" && -d "$SRC_IN/truchas/src/truchas" ]]; then
  SRC_IN="$SRC_IN/truchas"
else
  echo "cannot locate Truchas source under $SRC_IN" >&2; exit 1
fi
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
rsync -a --delete --exclude .git "$SRC_IN/" "$WORK/src/"
S="$WORK/src"

mkdir -p "$WORK/fake/bin" "$WORK/fake/include"
cat > "$WORK/fake/bin/swig" <<'EOS'
#!/bin/sh
echo ""
echo "SWIG Version 2.0.12"
EOS
chmod +x "$WORK/fake/bin/swig"

cat > "$S/config/linux-gcc.cmake" <<EOC
set(CMAKE_Fortran_FLAGS "-fimplicit-none -ffree-line-length-none -fallow-argument-mismatch -fallow-invalid-boz -w" CACHE STRING "")
set(PYTHON_LIBRARY /usr/lib/x86_64-linux-gnu/libpython3.10.so.1 CACHE FILEPATH "")
set(PYTHON_INCLUDE_DIR $WORK/fake/include CACHE PATH "")
set(SWIG_EXECUTABLE $WORK/fake/bin/swig CACHE FILEPATH "")
set(SWIG_DIR $WORK/fake CACHE PATH "")
set(SWIG_VERSION 2.0.12 CACHE STRING "")
set(NUMPY_INCLUDE_DIRS /usr/lib/python3/dist-packages/numpy/core/include CACHE PATH "")
set(NUMPY_VERSION 1.21 CACHE STRING "")
set(HDF5_hdf5_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5.so CACHE FILEPATH "")
set(HDF5_hdf5_hl_LIBRARY_RELEASE /opt/truchas-tpl/lib/libtruchas-hdf5_hl.so CACHE FILEPATH "")
set(EXODUS_LIBRARY /opt/truchas-tpl/lib/libexodus.so CACHE FILEPATH "")
set(EXODUS_VERSION 825 CACHE STRING "")
EOC

python3 - "$S" <<'EOP'
import sys, os, re
S = sys.argv[1]
def sub(rel, a, b, count=0):
    p = os.path.join(S, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    if a in s:
        s = s.replace(a, b) if count == 0 else s.replace(a, b, count)
        open(p, 'w').write(s)
def rsub(rel, pat, rep):
    p = os.path.join(S, rel)
    if not os.path.exists(p):
        return
    s = open(p).read()
    s2 = re.sub(pat, rep, s)
    if s2 != s:
        open(p, 'w').write(s2)
sub('cmake/Modules/FindNumPy.cmake', 'print numpy.get_include()', 'print(numpy.get_include())')
sub('cmake/Modules/FindNumPy.cmake', 'print numpy.__version__', 'print(numpy.__version__)')
sub('cmake/Modules/FindExodus.cmake', 'search_header_file(${exodusii_h} "EX_API_VERS_NODOT" EXODUS_VERSION)', 'set(EXODUS_VERSION 825)')
d = 'src/packages/danu/src/'
sub(d+'danu_dataset.h', 'herr_t danu_data_read_int(', 'hid_t danu_data_read_int(')
sub(d+'danu_dataset.h', 'herr_t danu_data_read_strings(', 'hid_t danu_data_read_strings(')
sub(d+'danu_dataset.h', 'herr_t danu_data_read_strings2(', 'hid_t danu_data_read_strings2(')
for f in ['soft', 'hard', 'external']:
    sub(d+'danu_link.h', 'herr_t danu_link_create_%s(' % f, 'hid_t danu_link_create_%s(' % f)
sub(d+'danu_mesh.h', 'herr_t mesh_create_coordinates(', 'hid_t mesh_create_coordinates(')
sub(d+'danu_mesh.h', 'hid_t  mesh_create_connectivity(', 'herr_t mesh_create_connectivity(')
sub(d+'h5_object.c', 'H5Oget_info_by_name(', 'H5Oget_info_by_name1(')
sub(d+'h5_object.c', 'H5O_info_t ', 'H5O_info1_t ')
rsub('src/truchas/flow/algebraic_turb_model_type.F90', r"(this%cmu,\s*)0\.05_r8\)", r"\1default=0.05_r8)")
rsub('src/truchas/flow/algebraic_turb_model_type.F90', r"(this%ke_fraction,\s*)0\.1_r8\)", r"\1default=0.1_r8)")
p = 'src/truchas/distributed_mesh/mesh_manager.F90'
for m in ['smesh', 'umesh']:
    sub(p, "call plist%%set ('mesh', any_mesh(%s))" % m,
        "block; type(any_mesh) :: am_; am_%%mesh => %s; call plist%%set ('mesh', am_); end block" % m)
sub('src/truchas/flow/turbulence_models.F90', "call pp%get('type', model, stat=stat)",
    "block; character(:), allocatable :: emsg_; call pp%get('type', model, stat=stat, errmsg=emsg_); end block")
sub('src/truchas/flow/flow_bc_factory_type.F90', "call plist%get(param, const, stat=stat)",
    "block; character(:), allocatable :: emsg_; call plist%get(param, const, stat=stat, errmsg=emsg_); end block")
sub('src/truchas/mesh_functions/bndry_face_func_type.F90',
"""    this%farray(:size(ftmp)) = ftmp
    this%farray(size(ftmp)+1)%f = f
""",
"""    block; integer :: jj_
    do jj_ = 1, size(ftmp)
      call move_alloc(ftmp(jj_)%f, this%farray(jj_)%f)
    end do
    end block
    allocate(this%farray(size(ftmp)+1)%f, source=f)
""")
rsub('src/truchas/utilities/integer_set_type.F90', r"elemental subroutine set_add \(this, value\)", "subroutine set_add (this, value)")
p = 'src/truchas/solver/hypre_ext.c'
pp = os.path.join(S, p)
if os.path.exists(pp):
    s = open(pp).read()
    if 'ext_hypre_init_' not in s:
        s = s.replace('#include "_hypre_parcsr_ls.h"\n',
            '#include "_hypre_parcsr_ls.h"\n\nstatic void ext_hypre_init_(void) { if (!HYPRE_Initialized()) HYPRE_Init(); }\n', 1)
        s = s.replace('ierr = HYPRE_IJMatrixCreate(', 'ext_hypre_init_();\n  ierr = HYPRE_IJMatrixCreate(')
        s = s.replace('ierr = HYPRE_IJVectorCreate(', 'ext_hypre_init_();\n  ierr = HYPRE_IJVectorCreate(')
        open(pp, 'w').write(s)
EOP

export TRUCHAS_SOURCE_DIR="$S"
export TRUCHAS_BUILD_DIR="$WORK/build"
export TRUCHAS_INSTALL_DIR="$WORK/install"
/opt/truchas-tools/configure-truchas.sh Release > "$WORK/configure.log" 2>&1 || {
  tail -40 "$WORK/configure.log" >&2; echo "configure failed" >&2; exit 1; }
ok=0
for i in 1 2 3 4 5; do
  if /opt/truchas-tools/build-truchas.sh --target truchas_exe -- -w dupbuild=warn -k 0 > "$WORK/build.log" 2>&1; then
    ok=1; break
  fi
done
if [[ $ok != 1 ]]; then
  grep -E "FAILED|Error|error:" -A6 "$WORK/build.log" | head -80 >&2
  echo "build failed" >&2; exit 1
fi
exe=""
for c in "$WORK"/build/src/truchas/t-*; do
  [[ -f $c && -x $c ]] && exe="$c"
done
[[ -n $exe ]] || { echo "truchas executable not found" >&2; exit 1; }
echo "$exe"
PREP_EOF
chmod +x "$SCRATCH/bin/prepare.sh"

base64 -d > "$SCRATCH/run/mesh1.g" <<'MESH_EOF'
Q0RGAgAAAAAAAAAKAAAAEwAAAApsZW5fc3RyaW5nAAAAAAAhAAAACGxlbl9saW5lAAAAUQAAAARm
b3VyAAAABAAAAAhsZW5fbmFtZQAAACEAAAAJdGltZV9zdGVwAAAAAAAAAAAAAAdudW1fZGltAAAA
AAMAAAAJbnVtX25vZGVzAAAAAAAAZAAAAAhudW1fZWxlbQAAADAAAAAKbnVtX2VsX2JsawAAAAAA
AQAAAA1udW1fc2lkZV9zZXRzAAAAAAAAAwAAAA5udW1fZWxfaW5fYmxrMQAAAAAAMAAAAA9udW1f
bm9kX3Blcl9lbDEAAAAACAAAAAxudW1fc2lkZV9zczEAAAAQAAAACm51bV9kZl9zczEAAAAAAEAA
AAAMbnVtX3NpZGVfc3MyAAAAEAAAAApudW1fZGZfc3MyAAAAAABAAAAADG51bV9zaWRlX3NzMwAA
ADAAAAAKbnVtX2RmX3NzMwAAAAAAwAAAAApudW1fcWFfcmVjAAAAAAABAAAADAAAAAcAAAALYXBp
X3ZlcnNpb24AAAAABQAAAAFAzCj2AAAAB3ZlcnNpb24AAAAABQAAAAFAzCj2AAAAGGZsb2F0aW5n
X3BvaW50X3dvcmRfc2l6ZQAAAAQAAAABAAAACAAAAAlmaWxlX3NpemUAAAAAAAAEAAAAAQAAAAEA
AAATbWF4aW11bV9uYW1lX2xlbmd0aAAAAAAEAAAAAQAAACAAAAAMaW50NjRfc3RhdHVzAAAABAAA
AAEAAAAAAAAABXRpdGxlAAAAAAAAAgAAACVjdWJpdChtZXNoMS5nKTogMDIvMTIvMjAxOTogMTY6
Mzg6MzUAAAAAAAAACwAAABkAAAAKdGltZV93aG9sZQAAAAAAAQAAAAQAAAAAAAAAAAAAAAYAAAAI
AAAAAAAAJ+QAAAAJZWJfc3RhdHVzAAAAAAAAAQAAAAgAAAAAAAAAAAAAAAQAAAAEAAAAAAAAB2QA
AAAIZWJfcHJvcDEAAAABAAAACAAAAAwAAAABAAAABG5hbWUAAAACAAAAA0lEAAAAAAAEAAAABAAA
AAAAAAdoAAAACXNzX3N0YXR1cwAAAAAAAAEAAAAJAAAAAAAAAAAAAAAEAAAADAAAAAAAAAdsAAAA
CHNzX3Byb3AxAAAAAQAAAAkAAAAMAAAAAQAAAARuYW1lAAAAAgAAAANJRAAAAAAABAAAAAwAAAAA
AAAHeAAAAAZjb29yZHgAAAAAAAEAAAAGAAAAAAAAAAAAAAAGAAADIAAAAAAAAAeEAAAABmNvb3Jk
eQAAAAAAAQAAAAYAAAAAAAAAAAAAAAYAAAMgAAAAAAAACqQAAAAGY29vcmR6AAAAAAABAAAABgAA
AAAAAAAAAAAABgAAAyAAAAAAAAANxAAAAAhlYl9uYW1lcwAAAAIAAAAIAAAAAwAAAAAAAAAAAAAA
AgAAACQAAAAAAAAQ5AAAAAhzc19uYW1lcwAAAAIAAAAJAAAAAwAAAAAAAAAAAAAAAgAAAGQAAAAA
AAARCAAAAApjb29yX25hbWVzAAAAAAACAAAABQAAAAMAAAAAAAAAAAAAAAIAAABkAAAAAAAAEWwA
AAAIY29ubmVjdDEAAAACAAAACgAAAAsAAAAMAAAAAQAAAAllbGVtX3R5cGUAAAAAAAACAAAABUhF
WDgAAAAAAAAABAAABgAAAAAAAAAR0AAAAAhlbGVtX3NzMQAAAAEAAAAMAAAAAAAAAAAAAAAEAAAA
QAAAAAAAABfQAAAACHNpZGVfc3MxAAAAAQAAAAwAAAAAAAAAAAAAAAQAAABAAAAAAAAAGBAAAAAN
ZGlzdF9mYWN0X3NzMQAAAAAAAAEAAAANAAAAAAAAAAAAAAAGAAACAAAAAAAAABhQAAAACGVsZW1f
c3MyAAAAAQAAAA4AAAAAAAAAAAAAAAQAAABAAAAAAAAAGlAAAAAIc2lkZV9zczIAAAABAAAADgAA
AAAAAAAAAAAABAAAAEAAAAAAAAAakAAAAA1kaXN0X2ZhY3Rfc3MyAAAAAAAAAQAAAA8AAAAAAAAA
AAAAAAYAAAIAAAAAAAAAGtAAAAAIZWxlbV9zczMAAAABAAAAEAAAAAAAAAAAAAAABAAAAMAAAAAA
AAAc0AAAAAhzaWRlX3NzMwAAAAEAAAAQAAAAAAAAAAAAAAAEAAAAwAAAAAAAAB2QAAAADWRpc3Rf
ZmFjdF9zczMAAAAAAAABAAAAEQAAAAAAAAAAAAAABgAABgAAAAAAAAAeUAAAAApxYV9yZWNvcmRz
AAAAAAADAAAAEgAAAAIAAAAAAAAAAAAAAAAAAAACAAAAhAAAAAAAACRQAAAACGVsZW1fbWFwAAAA
AQAAAAcAAAAAAAAAAAAAAAQAAADAAAAAAAAAJNQAAAAMZWxlbV9udW1fbWFwAAAAAQAAAAcAAAAA
AAAAAAAAAAQAAADAAAAAAAAAJZQAAAAMbm9kZV9udW1fbWFwAAAAAQAAAAYAAAAAAAAAAAAAAAQA
AAGQAAAAAAAAJlQAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAACAAAAA7/YAAAAAAAAv9gAAAAA
AAC/2AAAAAAAAL/YAAAAAAAAv8AAAAAAAAC/wAAAAAAAAL/AAAAAAAAAv8AAAAAAAAC/2AAAAAAA
AL/YAAAAAAAAv8AAAAAAAAC/wAAAAAAAAL/YAAAAAAAAv9gAAAAAAAC/wAAAAAAAAL/AAAAAAAAA
v9gAAAAAAAC/2AAAAAAAAL/AAAAAAAAAv8AAAAAAAAC/2AAAAAAAAL/YAAAAAAAAv8AAAAAAAAC/
wAAAAAAAAL/YAAAAAAAAv8AAAAAAAAC/2AAAAAAAAL/AAAAAAAAAv9gAAAAAAAC/wAAAAAAAAL/Y
AAAAAAAAv9gAAAAAAAC/wAAAAAAAAL/AAAAAAAAAv9gAAAAAAAC/wAAAAAAAAL/YAAAAAAAAv8AA
AAAAAAC/2AAAAAAAAL/AAAAAAAAAv9gAAAAAAAC/2AAAAAAAAL/AAAAAAAAAv8AAAAAAAAC/2AAA
AAAAAL/AAAAAAAAAv9gAAAAAAAC/wAAAAAAAAL/YAAAAAAAAv8AAAAAAAAA/wAAAAAAAAD/AAAAA
AAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAA
AAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/wAAAAAAA
AD/AAAAAAAAAP8AAAAAAAAA/v////////z/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAA
P8AAAAAAAAA/wAAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/
2AAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/Y
AAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/YAAAAAAAAP9gA
AAAAAAA/2AAAAAAAAD/YAAAAAAAAP9gAAAAAAAA/2AAAAAAAAD/YAAAAAAAAv+AAAAAAAAC/4AAA
AAAAAL/QAAAAAAAAv9AAAAAAAAC/4AAAAAAAAL/gAAAAAAAAv9AAAAAAAAG/0AAAAAAAAL/gAAAA
AAAAv9AAAAAAAAC/4AAAAAAAAL/QAAAAAAABv+AAAAAAAAC/0AAAAAAAAL/gAAAAAAAAv9AAAAAA
AAK/4AAAAAAAAL/QAAAAAAAAv+AAAAAAAAC/0AAAAAAAAAAAAAAAAAAAAAAAAAAAAAC8aAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAC8eAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
P9AAAAAAAAA/0AAAAAAAAD/QAAAAAAABP9AAAAAAAAA/0AAAAAAAAD/QAAAAAAAAP9AAAAAAAAA/
0AAAAAAAAD/QAAAAAAAAP9AAAAAAAAA/4AAAAAAAAD/gAAAAAAAAP+AAAAAAAAA/4AAAAAAAAD/g
AAAAAAAAP+AAAAAAAAA/4AAAAAAAAD/gAAAAAAAAP+AAAAAAAAA/4AAAAAAAAL/gAAAAAAAAv+AA
AAAAAAC/z////////7/QAAAAAAAAv+AAAAAAAAC/z////////7/gAAAAAAAAv9AAAAAAAAC/4AAA
AAAAAL/QAAAAAAAAPGAAAAAAAAC8cAAAAAAAALxwAAAAAAAAPHAAAAAAAAA8cAAAAAAAAD/QAAAA
AAABP9AAAAAAAAA/0AAAAAAAAD/QAAAAAAAAP9AAAAAAAAA/4AAAAAAAAD/gAAAAAAAAP+AAAAAA
AAA/4AAAAAAAAD/gAAAAAAAAv+AAAAAAAAC/4AAAAAAAAL/QAAAAAAAAv9AAAAAAAAC/4AAAAAAA
AL/QAAAAAAAAv+AAAAAAAAC/0AAAAAAAAL/gAAAAAAAAv9AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP9AAAAAAAAA/0AAAAAAAAD/QAAAAAAAAP9AAAAAAAAA/
0AAAAAAAAD/gAAAAAAAAP+AAAAAAAAA/4AAAAAAAAD/gAAAAAAAAP+AAAAAAAAA/4AAAAAAAAD/Q
AAAAAAAAP9AAAAAAAAA/4AAAAAAAAD/gAAAAAAAAP9AAAAAAAAA/0AAAAAAAAT/gAAAAAAAAAAAA
AAAAAAAAAAAAAAAAADxwAAAAAAAAPGgAAAAAAAC/0AAAAAAAAL/QAAAAAAAAv9AAAAAAAAC/0AAA
AAAAAL/gAAAAAAAAv+AAAAAAAAC/4AAAAAAAAL/gAAAAAAAAP9AAAAAAAAA/4AAAAAAAAD/P////
////P+AAAAAAAAAAAAAAAAAAADxgAAAAAAAAv9AAAAAAAAC/0AAAAAAAAL/gAAAAAAAAv+AAAAAA
AAA/0AAAAAAAAD/gAAAAAAAAP9AAAAAAAAE/4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAC/0AAAAAAA
AL/QAAAAAAAAv+AAAAAAAAC/4AAAAAAAAD/QAAAAAAAAP+AAAAAAAAA/0AAAAAAAAD/gAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAL/QAAAAAAAAv9AAAAAAAAC/4AAAAAAAAL/gAAAAAAAAP+AAAAAAAAA/
0AAAAAAAAD/QAAAAAAABP+AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAv9AAAAAAAAC/0AAAAAAAAL/g
AAAAAAAAv+AAAAAAAAA/z////////z/gAAAAAAAAPIAAAAAAAAC/0AAAAAAAAL/gAAAAAAAAP9AA
AAAAAAE/4AAAAAAAAAAAAAAAAAAAv9AAAAAAAAC/4AAAAAAAAD/QAAAAAAAAP+AAAAAAAAA8cAAA
AAAAAL/QAAAAAAAAv+AAAAAAAAA/4AAAAAAAAD/QAAAAAAAAP9AAAAAAAAA/4AAAAAAAAAAAAAAA
AAAAAAAAAAAAAAC/0AAAAAAAAL/QAAAAAAAAv+AAAAAAAAC/4AAAAAAAAD/QAAAAAAAAP+AAAAAA
AAAAAAAAAAAAAL/QAAAAAAAAv+AAAAAAAAA/0AAAAAAAAD/gAAAAAAAAAAAAAAAAAAC/0AAAAAAA
AL/gAAAAAAAAP9AAAAAAAAA/4AAAAAAAAAAAAAAAAAAAv9AAAAAAAAC/4AAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGxlZnQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAHJpZ2h0AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAHNpZGVzAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAB4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB5AAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB6AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAQAAAAIAAAADAAAABAAAAAUAAAAGAAAABwAAAAgAAAACAAAACQAAAAoAAAADAAAABgAAAAsA
AAAMAAAABwAAAAkAAAANAAAADgAAAAoAAAALAAAADwAAABAAAAAMAAAADQAAABEAAAASAAAADgAA
AA8AAAATAAAAFAAAABAAAAAEAAAAAwAAABUAAAAWAAAACAAAAAcAAAAXAAAAGAAAAAMAAAAKAAAA
GQAAABUAAAAHAAAADAAAABoAAAAXAAAACgAAAA4AAAAbAAAAGQAAAAwAAAAQAAAAHAAAABoAAAAO
AAAAEgAAAB0AAAAbAAAAEAAAABQAAAAeAAAAHAAAABYAAAAVAAAAHwAAACAAAAAYAAAAFwAAACEA
AAAiAAAAFQAAABkAAAAjAAAAHwAAABcAAAAaAAAAJAAAACEAAAAZAAAAGwAAACUAAAAjAAAAGgAA
ABwAAAAmAAAAJAAAABsAAAAdAAAAJwAAACUAAAAcAAAAHgAAACgAAAAmAAAAIAAAAB8AAAApAAAA
KgAAACIAAAAhAAAAKwAAACwAAAAfAAAAIwAAAC0AAAApAAAAIQAAACQAAAAuAAAAKwAAACMAAAAl
AAAALwAAAC0AAAAkAAAAJgAAADAAAAAuAAAAJQAAACcAAAAxAAAALwAAACYAAAAoAAAAMgAAADAA
AAAFAAAABgAAAAcAAAAIAAAAMwAAADQAAAA1AAAANgAAAAYAAAALAAAADAAAAAcAAAA0AAAANwAA
ADgAAAA1AAAACwAAAA8AAAAQAAAADAAAADcAAAA5AAAAOgAAADgAAAAPAAAAEwAAABQAAAAQAAAA
OQAAADsAAAA8AAAAOgAAAAgAAAAHAAAAFwAAABgAAAA2AAAANQAAAD0AAAA+AAAABwAAAAwAAAAa
AAAAFwAAADUAAAA4AAAAPwAAAD0AAAAMAAAAEAAAABwAAAAaAAAAOAAAADoAAABAAAAAPwAAABAA
AAAUAAAAHgAAABwAAAA6AAAAPAAAAEEAAABAAAAAGAAAABcAAAAhAAAAIgAAAD4AAAA9AAAAQgAA
AEMAAAAXAAAAGgAAACQAAAAhAAAAPQAAAD8AAABEAAAAQgAAABoAAAAcAAAAJgAAACQAAAA/AAAA
QAAAAEUAAABEAAAAHAAAAB4AAAAoAAAAJgAAAEAAAABBAAAARgAAAEUAAAAiAAAAIQAAACsAAAAs
AAAAQwAAAEIAAABHAAAASAAAACEAAAAkAAAALgAAACsAAABCAAAARAAAAEkAAABHAAAAJAAAACYA
AAAwAAAALgAAAEQAAABFAAAASgAAAEkAAAAmAAAAKAAAADIAAAAwAAAARQAAAEYAAABLAAAASgAA
ADMAAAA0AAAANQAAADYAAABMAAAATQAAAE4AAABPAAAANAAAADcAAAA4AAAANQAAAE0AAABQAAAA
UQAAAE4AAAA3AAAAOQAAADoAAAA4AAAAUAAAAFIAAABTAAAAUQAAADkAAAA7AAAAPAAAADoAAABS
AAAAVAAAAFUAAABTAAAANgAAADUAAAA9AAAAPgAAAE8AAABOAAAAVgAAAFcAAAA1AAAAOAAAAD8A
AAA9AAAATgAAAFEAAABYAAAAVgAAADgAAAA6AAAAQAAAAD8AAABRAAAAUwAAAFkAAABYAAAAOgAA
ADwAAABBAAAAQAAAAFMAAABVAAAAWgAAAFkAAAA+AAAAPQAAAEIAAABDAAAAVwAAAFYAAABbAAAA
XAAAAD0AAAA/AAAARAAAAEIAAABWAAAAWAAAAF0AAABbAAAAPwAAAEAAAABFAAAARAAAAFgAAABZ
AAAAXgAAAF0AAABAAAAAQQAAAEYAAABFAAAAWQAAAFoAAABfAAAAXgAAAEMAAABCAAAARwAAAEgA
AABcAAAAWwAAAGAAAABhAAAAQgAAAEQAAABJAAAARwAAAFsAAABdAAAAYgAAAGAAAABEAAAARQAA
AEoAAABJAAAAXQAAAF4AAABjAAAAYgAAAEUAAABGAAAASwAAAEoAAABeAAAAXwAAAGQAAABjAAAA
DQAAAA4AAAAPAAAAEAAAAAkAAAAKAAAACwAAAAwAAAAFAAAABgAAAAcAAAAIAAAAAQAAAAIAAAAD
AAAABAAAAAUAAAAFAAAABQAAAAUAAAAFAAAABQAAAAUAAAAFAAAABQAAAAUAAAAFAAAABQAAAAUA
AAAFAAAABQAAAAU/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAA
AD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAA
P/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAA
AAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAA
AAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAAAAACEAAAAiAAAAIwAAACQAAAAlAAAAJgAAACcAAAAoAAAAKQAAACoAAAArAAAA
LAAAAC0AAAAuAAAALwAAADAAAAAGAAAABgAAAAYAAAAGAAAABgAAAAYAAAAGAAAABgAAAAYAAAAG
AAAABgAAAAYAAAAGAAAABgAAAAYAAAAGP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAA
AAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAA
AAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAA
AD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAA
P/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAAAAAABAAAAAgAAAAMAAAAEAAAAEQAAABIAAAATAAAAFAAA
ACEAAAAiAAAAIwAAACQAAAAhAAAAJQAAACkAAAAtAAAAEQAAABUAAAAZAAAAHQAAAAEAAAAFAAAA
CQAAAA0AAAAtAAAALgAAAC8AAAAwAAAAHQAAAB4AAAAfAAAAIAAAAA0AAAAOAAAADwAAABAAAAAw
AAAALAAAACgAAAAkAAAAIAAAABwAAAAYAAAAFAAAABAAAAAMAAAACAAAAAQAAAABAAAAAQAAAAEA
AAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAEAAAABAAAAAQAAAAEAAAABAAA
AAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAADAAAAAwAAAAMAAAADAAAAAwAAAAMAAAADAAAA
AwAAAAMAAAADAAAAAwAAAAMAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAACAAAAAgAAAAIAAAAC
AAAAAgAAAAI/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAA
AAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAA
AAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAA
AD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAA
P/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAA
AAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAA
AAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAA
AD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAA
P/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAA
AAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAA
AAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAA
AAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAA
AD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAA
P/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/
8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/w
AAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AAAAAAAAA/8AAAAAAAAD/wAAAAAAAAP/AA
AAAAAABDVUJJVAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAxNS4zAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAwMi8xMi8yMDE5AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAxNjozODozNQAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAgAAAAMAAAAEAAAABQAAAAYAAAAHAAAACAAA
AAkAAAAKAAAACwAAAAwAAAANAAAADgAAAA8AAAAQAAAAEQAAABIAAAATAAAAFAAAABUAAAAWAAAA
FwAAABgAAAAZAAAAGgAAABsAAAAcAAAAHQAAAB4AAAAfAAAAIAAAACEAAAAiAAAAIwAAACQAAAAl
AAAAJgAAACcAAAAoAAAAKQAAACoAAAArAAAALAAAAC0AAAAuAAAALwAAADAAAAABAAAAAgAAAAMA
AAAEAAAABQAAAAYAAAAHAAAACAAAAAkAAAAKAAAACwAAAAwAAAANAAAADgAAAA8AAAAQAAAAEQAA
ABIAAAATAAAAFAAAABUAAAAWAAAAFwAAABgAAAAZAAAAGgAAABsAAAAcAAAAHQAAAB4AAAAfAAAA
IAAAACEAAAAiAAAAIwAAACQAAAAlAAAAJgAAACcAAAAoAAAAKQAAACoAAAArAAAALAAAAC0AAAAu
AAAALwAAADAAAAAJAAAAKQAAAD4AAAAMAAAADQAAAC8AAABTAAAAEgAAACoAAAA/AAAAMAAAAFQA
AAArAAAAQAAAADEAAABVAAAAGgAAAB4AAAAcAAAAKAAAADsAAAALAAAAVgAAABMAAAA8AAAAVwAA
AD0AAABYAAAAHwAAACcAAAA4AAAACgAAAFkAAAAUAAAAOQAAAFoAAAA6AAAAWwAAACAAAAAmAAAA
NQAAAAYAAABHAAAACAAAADYAAABIAAAANwAAAEkAAAAdAAAAIQAAAA4AAAAyAAAAXAAAAA8AAAAz
AAAAXQAAADQAAABeAAAAGwAAACUAAABfAAAAEAAAAGAAAABhAAAAJAAAAGIAAAARAAAAYwAAAGQA
AAAjAAAARAAAAAcAAABFAAAARgAAACIAAAABAAAALAAAAEoAAAADAAAALQAAAEsAAAAuAAAATAAA
ABYAAAAZAAAATQAAAAQAAABOAAAATwAAABgAAABQAAAABQAAAFEAAABSAAAAFwAAAEEAAAACAAAA
QgAAAEMAAAAV
MESH_EOF
cat > "$SCRATCH/run/a.inp" <<'DECK_EOF'
verification deck a

&MESH
  mesh_file = 'mesh1.g'
/

&OUTPUTS
  output_t  = 0.0, 1.5
  output_dt = 1.5
/

A kludge to force hitting the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 1.5
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  heat_transport = .true.
/

&NUMERICS
  dt_init = 0.1
  dt_grow = 1.05
  dt_min  = 1.0e-3
  dt_max  = 1.0
/

&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
/

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/

&FLOW_BC
  name = 'inlet'
  condition = 'velocity'
  face_set_ids = 1
  data_constant = 0.25, 0.0, 0.0
  inflow_material = 1
  inflow_temperature = 4.0
/

&DIFFUSION_SOLVER
  stepping_method = 'Non-adaptive BDF1'
  residual_atol = 1.0e-15
  residual_rtol = 1.0e-6
  max_nlk_itr = 10
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/

&DS_BOUNDARY_CONDITION
  name = 'all'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1, 2, 3
  data_constant = 0.0
/

Entirely void initially
&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 2
  velocity = 1.0, 0.0, 0.0
  temperature = 0.0
/

&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0 ! not void
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity', property_constant(3) = 1.0
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/

&MATERIAL
  material_name = 'void'
  material_number = 2
  density = 0.0
  material_feature = 'background'
/
DECK_EOF
cat > "$SCRATCH/run/b.inp" <<'DECK_EOF'
verification deck b

&MESH
  mesh_file = 'mesh1.g'
/

&OUTPUTS
  output_t  = 0.0, 20.0
  output_dt = 20.0
/

A kludge to force hitting the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 20.0
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  heat_transport = .true.
/

&NUMERICS
  dt_init = 0.1
  dt_grow = 1.05
  dt_min  = 1.0e-3
  dt_max  = 1.0
/

&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
/

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/

&FLOW_BC
  name = 'inlet'
  condition = 'velocity'
  face_set_ids = 1
  data_constant = 0.25, 0.0, 0.0
  inflow_temperature = 3.0
/

&FLOW_BC
  name = 'outlet'
  condition = 'pressure'
  face_set_ids = 2
  data_constant = 0.0
/

&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-4
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-4
  nlk_tol = 5e-3
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/

&DS_BOUNDARY_CONDITION
  name = 'inlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'outlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 2
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'sides'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 3
  data_constant = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 0.25, 0.0, 0.0
  temperature = 1.0
/

&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0 ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity', property_constant(3) = 1e-2
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
DECK_EOF
cat > "$SCRATCH/run/c.inp" <<'DECK_EOF'
verification deck c

&MESH
  mesh_file = 'mesh1.g'
/

&OUTPUTS
  output_t  = 0.0, 8.0
  output_dt = 8.0
/

A kludge to force hitting the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 8.0
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  heat_transport = .true.
/

&NUMERICS
  dt_init = 0.1
  dt_grow = 1.05
  dt_min  = 1.0e-3
  dt_max  = 1.0
/

&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
/

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/

&FLOW_BC
  name = 'inlet'
  condition = 'pressure'
  face_set_ids = 1
  data_constant = 0.1
  inflow_temperature = 3.0
/

&FLOW_BC
  name = 'outlet'
  condition = 'pressure'
  face_set_ids = 2
  data_constant = 0.0
/

&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-4
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-4
  nlk_tol = 5e-3
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/

&DS_BOUNDARY_CONDITION
  name = 'inlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'outlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 2
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'sides'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 3
  data_constant = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 0.0, 0.0, 0.0
  temperature = 1.0
/

&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0 ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity', property_constant(3) = 1e-2
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
DECK_EOF
cat > "$SCRATCH/run/d.inp" <<'DECK_EOF'
verification deck d

&MESH
  mesh_file = 'mesh1.g'
/

&OUTPUTS
  output_t  = 0.0, 20.0
  output_dt = 20.0
/

A kludge to force hitting the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 20.0
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  heat_transport = .true.
/

&NUMERICS
  dt_init = 0.1
  dt_grow = 1.05
  dt_min  = 1.0e-3
  dt_max  = 1.0
/

&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
/

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/

&FLOW_BC
  name = 'inlet'
  condition = 'velocity'
  face_set_ids = 1
  data_constant = 0.25, 0.0, 0.0
/

&FLOW_BC
  name = 'outlet'
  condition = 'pressure'
  face_set_ids = 2
  data_constant = 0.0
/

&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-4
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-4
  nlk_tol = 5e-3
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/

&DS_BOUNDARY_CONDITION
  name = 'inlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'outlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 2
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'sides'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 3
  data_constant = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 0.25, 0.0, 0.0
  temperature = 1.0
/

&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0 ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity', property_constant(3) = 1e-2
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
DECK_EOF
cat > "$SCRATCH/run/e.inp" <<'DECK_EOF'
verification deck e

&MESH
  mesh_file = 'mesh1.g'
/

&OUTPUTS
  output_t  = 0.0, 20.0
  output_dt = 20.0
/

A kludge to force hitting the final time exactly
&SIMULATION_CONTROL
  phase_start_times = 20.0
  phase_init_dt_factor = 1.0
/

&PHYSICS
  flow = .true.
  heat_transport = .true.
/

&NUMERICS
  dt_init = 0.1
  dt_grow = 1.05
  dt_min  = 1.0e-3
  dt_max  = 1.0
/

&FLOW
  inviscid = t
  courant_number = 0.25
  subcycles = 2
/

&FLOW_PRESSURE_SOLVER
  rel_tol = 0.0
  abs_tol = 1e-12
  max_ds_iter = 50
  max_amg_iter = 50
  krylov_method = "cg"
/

&FLOW_BC
  name = 'inlet'
  condition = 'velocity'
  face_set_ids = 1
  data_constant = 0.25, 0.0, 0.0
  inflow_temperature = 3.0
/

&FLOW_BC
  name = 'outlet'
  condition = 'pressure'
  face_set_ids = 2
  data_constant = 0.0
  inflow_temperature = 7.0
/

&DIFFUSION_SOLVER
  abs_temp_tol = 0.0
  rel_temp_tol = 1.0e-4
  abs_enthalpy_tol = 0.0
  rel_enthalpy_tol = 1.0e-4
  nlk_tol = 5e-3
  nlk_preconditioner = 'ssor'
  verbose_stepping = .true.
/

&DS_BOUNDARY_CONDITION
  name = 'inlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 1
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'outlet'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 2
  data_constant = 0.0
/

&DS_BOUNDARY_CONDITION
  name = 'sides'
  variable = 'temperature'
  condition = 'flux'
  face_set_ids = 3
  data_constant = 0.0
/

&BODY
  surface_name = 'from mesh file'
  mesh_material_number = 1
  material_number = 1
  velocity = 0.25, 0.0, 0.0
  temperature = 1.0
/

&MATERIAL
  material_name = 'water'
  material_number = 1
  density = 1.0 ! not void
  material_feature = 'background'
/

&PHASE
  name = 'water'
  property_name(1) = 'density', property_constant(1) = 1.0
  property_name(2) = 'specific heat', property_constant(2) = 1.0
  property_name(3) = 'conductivity', property_constant(3) = 1e-2
/

&MATERIAL_SYSTEM
  name = 'water'
  phases = 'water'
/
DECK_EOF

echo "verify: building Truchas from $SRC" >&2
EXE="$("$SCRATCH/bin/prepare.sh" "$SRC" "$SCRATCH/work" | tail -n 1)" || fail "build failed"
[[ -x "$EXE" ]] || fail "no executable"

MPIFLAGS=(--oversubscribe)
[[ $(id -u) == 0 ]] && MPIFLAGS+=(--allow-run-as-root)

cat > "$SCRATCH/check.py" <<'PY_EOF'
import sys, h5py, numpy as np
h5, target, tol, mode = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
f = h5py.File(h5, 'r')
sd = f['Simulations/MAIN/Series Data']
keys = sorted(sd.keys(), key=lambda s: int(s.split()[-1]))
g = sd[keys[-1]]
T = np.asarray(g['Z_TEMP'][()]).ravel()
if mode == 'fluid':
    vof = np.asarray(g['VOF'][()])
    mask = vof[:, 0] > 0.0
    if mask.sum() == 0:
        print('no fluid cells'); sys.exit(1)
else:
    mask = np.ones(T.size, bool)
err = np.max(np.abs(T[mask] - target))
print('time=%g ncells=%d max|T-%g|=%.3e tol=%.1e' % (g.attrs['time'], mask.sum(), target, err, tol))
sys.exit(0 if np.isfinite(err) and err <= tol else 1)
PY_EOF

run_case() {
  local name=$1 target=$2 tol=$3 mode=$4 tend=$5
  ( cd "$SCRATCH/run" && rm -rf "${name}_output" && \
    timeout 900 mpirun "${MPIFLAGS[@]}" -np 4 "$EXE" "$name.inp" > "$name.log" 2>&1 ) || {
      grep -E "FATAL|ERROR|Error" "$SCRATCH/run/$name.log" | head -5 >&2
      fail "case $name: truchas run failed"; }
  local h5="$SCRATCH/run/${name}_output/${name}.h5"
  [[ -f $h5 ]] || fail "case $name: no output file"
  python3 - "$h5" "$tend" <<'PY2_EOF' || fail "case $name: final time not reached"
import sys,h5py
sd=h5py.File(sys.argv[1],'r')['Simulations/MAIN/Series Data']
k=sorted(sd.keys(), key=lambda s:int(s.split()[-1]))[-1]
sys.exit(0 if abs(float(sd[k].attrs['time'])-float(sys.argv[2]))<1e-6 else 1)
PY2_EOF
  echo -n "case $name: " >&2
  python3 "$SCRATCH/check.py" "$h5" "$target" "$tol" "$mode" >&2 || fail "case $name: temperature check failed"
}

# a: FHT solver, void-filled pipe, velocity inlet with inflow_temperature=4
run_case a 4.0 1.0e-10 fluid 1.5
# b: HTSD solver, fluid at T=1 flushed by velocity inlet at T=3
run_case b 3.0 1.0e-4 all 20.0
# c: HTSD solver, pressure-driven inlet at T=3
run_case c 3.0 1.0e-4 all 8.0
# d: no inflow_temperature -> default (receiving-cell temperature) retained
run_case d 1.0 1.0e-8 all 20.0
# e: inflow_temperature also given on an outflow-only pressure boundary; must not affect result
run_case e 3.0 1.0e-4 all 20.0

echo PASS
exit 0
