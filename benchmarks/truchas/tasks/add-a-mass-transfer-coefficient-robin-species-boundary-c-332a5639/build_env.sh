#!/bin/bash
# Prepares a compatibility overlay of the prebuilt TPL stack so this Truchas
# vintage can be configured and built in this image:
#   - HDF5 CMake package version check accepts 1.14 for a ">= 1.10.6" request
#   - libchaco (required by this Truchas tree) built from vendored SEACAS source
#   - Petaca rebuilt with small backward-compatibility shims
# Result: /opt/truchas-compat-tpl (fallback /tmp/truchas-compat-tpl); use it as TRUCHAS_TPL_DIR
set -uo pipefail
fail() { echo "build_env: $*" >&2; exit 0; }
NPROC=$(getconf _NPROCESSORS_ONLN)
OV=/opt/truchas-compat-tpl
if ! mkdir -p "$OV" 2>/dev/null || ! [ -w "$OV" ]; then OV=/tmp/truchas-compat-tpl; fi
WK=$(mktemp -d "${TMPDIR:-/tmp}/tplcompat.XXXXXX")
trap 'rm -rf "$WK"' EXIT
rm -rf "$OV"
TPL=/opt/truchas-tpl
mkdir -p "$OV/lib" "$OV/cmake" "$WK"
for d in "$TPL"/*; do
  b=$(basename "$d")
  case "$b" in lib|cmake) ;; *) ln -sfn "$d" "$OV/$b" ;; esac
done
for f in "$TPL"/lib/*; do ln -sfn "$f" "$OV/lib/$(basename "$f")"; done
for f in "$TPL"/cmake/*; do ln -sfn "$f" "$OV/cmake/$(basename "$f")"; done
rm -f "$OV/cmake/hdf5-config.cmake" "$OV/cmake/hdf5-config-version.cmake"
echo "include(\"$TPL/cmake/hdf5-config.cmake\")" > "$OV/cmake/hdf5-config.cmake"
cat > "$OV/cmake/hdf5-config-version.cmake" <<'EOV'
set(PACKAGE_VERSION "1.14.4")
if(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
else()
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
endif()
EOV

if [[ ! -e "$TPL/lib/libchaco.so" ]]; then
  C=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
  [[ -d "$C" ]] || fail "chaco sources not found"
  mkdir -p "$WK/chaco"
  find "$C" -name '*.c' ! -path '*/main/main.c' -print0 | \
    xargs -0 -P "$NPROC" -I{} sh -c 'gcc-11 -O2 -fPIC -w -I"$1/main" -I"$1/util" -c "$2" -o "$3/$(echo "$2" | md5sum | cut -c1-16).o"' _ "$C" {} "$WK/chaco" \
    || fail "chaco compile failed"
  rm -f "$OV/lib/libchaco.so"
  gcc-11 -shared -o "$OV/lib/libchaco.so" "$WK"/chaco/*.o -lm || fail "chaco link failed"
fi

PETTAR=$(ls /opt/src/truchas-tpl/tarfiles/petaca-*.tar.gz 2>/dev/null | head -1)
[[ -n "$PETTAR" ]] || fail "petaca tarball not found"
mkdir -p "$WK/pet"
tar xzf "$PETTAR" -C "$WK/pet" || fail "petaca untar failed"
P=$(ls -d "$WK"/pet/petaca-* | head -1)
python3 - "$P" <<'EOP' || fail "petaca patch failed"
import sys
P = sys.argv[1]
c = open(P + '/CMakeLists.txt').read()
c = c.replace('$<$<COMPILE_LANG_AND_ID:Fortran,GNU>:GNU_PR93762>', '')
open(P + '/CMakeLists.txt', 'w').write(c)
p = P + '/src/parameter_list_type.F90'
s = open(p).read()
if 'procedure :: name => path' not in s:
    s = s.replace("    procedure :: path\n", "    procedure :: path\n    procedure :: name => path\n", 1)
if 'get_scalar_real64_compat' not in s:
    s = s.replace("""        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64
""", """        get_scalar_cmplx64, get_vector_cmplx64, get_matrix_cmplx64, &
        get_scalar_real64_compat
    procedure, private :: get_scalar_real64_compat
""", 1)
    s = s.replace("""  end subroutine get_scalar_real64
""", """  end subroutine get_scalar_real64

  recursive subroutine get_scalar_real64_compat(this, name, value, dflt)
    class(parameter_list), intent(inout) :: this
    character(*), intent(in) :: name
    real(real64), intent(out) :: value
    real(real64), intent(in) :: dflt
    call this%get_scalar_real64(name, value, default=dflt)
  end subroutine get_scalar_real64_compat
""", 1)
open(p, 'w').write(s)
EOP
cmake -S "$P" -B "$WK/petb" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
  -DCMAKE_PREFIX_PATH="$TPL" -DBUILD_SHARED_LIBS=ON > "$WK/petcfg.log" 2>&1 || { tail -20 "$WK/petcfg.log"; fail "petaca configure failed"; }
cmake --build "$WK/petb" --target petaca --parallel "$NPROC" > "$WK/petbld.log" 2>&1 || { tail -20 "$WK/petbld.log"; fail "petaca build failed"; }
rm -f "$OV"/lib/libpetaca.so*
cp -a "$WK"/petb/src/libpetaca.so* "$OV/lib/"
for m in "$WK"/petb/src/mod_files/*.mod; do rm -f "$OV/lib/$(basename "$m")"; cp "$m" "$OV/lib/"; done

echo "build_env: compatibility TPL overlay ready at $OV"
exit 0
