#!/bin/bash
# Prepare the third-party library prefix so that this Truchas revision can be
# configured, built and run with the container's prebuilt TPLs:
#   * add a Chaco library (built from the vendored SEACAS sources), which also
#     performs the HYPRE_Initialize() call that the installed HYPRE requires;
#   * rebuild Petaca with the parameter_list API this Truchas revision expects.
# Idempotent; modifies only the TPL prefix.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
MARK="$TPL/.abc-runner-compat-v1"
[[ -f $MARK ]] && exit 0
if [[ ! -w "$TPL/lib" ]]; then
  echo "WARNING: $TPL/lib is not writable; TPL compatibility setup skipped" >&2
  exit 0
fi

CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco
PETACA_SRC=/opt/build/truchas-tpl/petaca/src/petaca
W=$(mktemp -d "${TMPDIR:-/tmp}/tplenv.XXXXXX")
trap 'rm -rf "$W"' EXIT

mkdir -p "$W/chaco"
( cd "$CHACO_SRC"
  find . -name '*.c' ! -path './main/main.c' | while read -r f; do
    gcc-11 -O2 -fPIC -w -Imain -Iutil -c "$f" -o "$W/chaco/$(echo "$f" | tr '/.' '__').o"
  done )
cat > "$W/hinit.c" <<'CEOF'
int HYPRE_Initialize(void);
__attribute__((constructor)) static void abcrunner_hypre_init(void) { HYPRE_Initialize(); }
CEOF
gcc-11 -O2 -fPIC -c "$W/hinit.c" -o "$W/chaco/zz_hinit.o"
gcc-11 -shared -o "$TPL/lib/libchaco.so" "$W"/chaco/*.o -Wl,--no-as-needed \
  -L"$TPL/lib" -lHYPRE -Wl,-rpath,"$TPL/lib" -lm

cp -r "$PETACA_SRC" "$W/petaca"
P="$W/petaca/src/parameter_list_type.F90"
sed -i 's/stat, errmsg, default)/default, stat, errmsg)/' "$P"
sed -i 's/^    procedure :: path$/    procedure :: path\n    procedure :: name => path/; s/^    procedure :: set_path$/    procedure :: set_path\n    procedure :: set_name => set_path/' "$P"
cmake -S "$W/petaca" -B "$W/pb" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_Fortran_COMPILER=gfortran-11 -DCMAKE_C_COMPILER=gcc-11 \
  -DYAJL_INCLUDE_DIR="$TPL/include" -DYAJL_LIBRARY="$TPL/lib/libyajl.so" \
  -DCMAKE_INSTALL_PREFIX="$W/pi" -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF >/dev/null
cmake --build "$W/pb" --parallel >/dev/null
cmake --install "$W/pb" >/dev/null
cp -f "$W"/pi/lib/* "$TPL/lib/"

touch "$MARK"
echo "TPL compatibility setup complete: $TPL"
