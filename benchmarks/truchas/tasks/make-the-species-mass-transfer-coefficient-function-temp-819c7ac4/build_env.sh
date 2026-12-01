#!/bin/bash
# Environment preparation for the Truchas MTC task.
#  1. The prebuilt TPL prefix lacks libchaco; build it from the vendored SEACAS
#     sources already present in the image and install it into the TPL prefix.
#  2. Apply small compatibility shims so this (2023) Truchas snapshot builds and
#     runs against the newer Petaca/HYPRE in the image. These are unrelated to
#     the task itself and are idempotent.
set -euo pipefail

TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
CHACO_SRC=/opt/build/truchas-tpl/exodus/src/exodus/packages/seacas/libraries/chaco

if [[ ! -f $TPL/lib/libchaco.so && -d $CHACO_SRC ]]; then
  (
    cd "$CHACO_SRC"
    srcs=()
    for d in assign bpmatch coarsen connect eigen graph inertial input internal klspiff \
             klvspiff main misc optimize refine_map refine_part submain symmlq tinvit util; do
      for f in $(tr '\n\t' '  ' < "$d/CMakeLists.txt" | sed 's/add_sources(chaco//; s/)//'); do
        srcs+=("$d/$f")
      done
    done
    gcc-11 -O2 -fPIC -shared -w -Imain -Iutil "${srcs[@]}" -o "$TPL/lib/libchaco.so" -lm
  )
fi

apply_shims() {
  local t=$1
  [[ -f $t/CMakeLists.txt && -d $t/src/truchas ]] || return 0
  grep -rlE '\b(params|plist)%name\(\)' "$t/src" 2>/dev/null | while read -r f; do
    sed -i -E 's/\b(params|plist)%name\(\)/\1%path()/g' "$f"
  done
  local f=$t/src/tools/RadE/patching/re_patch_type.F90
  [[ -f $f ]] && sed -i "s/params%set_name('patches')/params%set_path('patches')/" "$f"
  f=$t/src/truchas/flow/algebraic_turb_model_type.F90
  [[ -f $f ]] && sed -i -E "s/params%get\('cmu', this%cmu, 0.05_r8\)/params%get('cmu', this%cmu, default=0.05_r8)/; s/params%get\('ke fraction', this%ke_fraction, 0.1_r8\)/params%get('ke fraction', this%ke_fraction, default=0.1_r8)/" "$f"
  f=$t/src/truchas/solver/hypre_ext.c
  if [[ -f $f ]] && ! grep -q HYPRE_Initialize "$f"; then
    sed -i -E 's/^(  ierr = HYPRE_IJ(Matrix|Vector)Create\(MPI_COMM_WORLD)/  if (!HYPRE_Initialized()) HYPRE_Initialize();\n\1/' "$f"
  fi
}

for t in "${TRUCHAS_SOURCE_DIR:-/workspace/truchas}" /workspace/truchas /workspace "${ABC_RUNNER_WORKSPACE:-/nonexistent}"; do
  apply_shims "$t"
done

exit 0
