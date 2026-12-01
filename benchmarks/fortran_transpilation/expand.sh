#!/usr/bin/env bash
# Expand the fortran_transpilation task group into a fully abc-runner-loadable
# group directory.
#
#   fortran_transpilation/expand.sh <outdir>
#
# Produces <outdir>/fortran_transpilation/ containing:
#   group.yaml, Dockerfile.jinja2, group_prompt.md
#   linpack-<routine>/            (one per phase-1 routine)
#     prompt.md, build_env.sh, workspace/, verification/verify_solution.sh
#
# The LINPACK->Rust tasks are generated deterministically from the obfuscated
# Fortran corpus in linpack/ by generate_fortran_tasks.py, then populated with
# hidden Rust oracle checkers by populate_phase1_oracles.py.
#
# Requirements (present in the fortran_transpilation runtime container built
# from Dockerfile.jinja2): python3 with fparser, gfortran, and the Rust
# toolchain (rustc/cargo). Run this INSIDE that container or the standalone
# expand.Dockerfile image, e.g. via `ch-run` (see the top-level README.md).
set -euo pipefail

GROUP_ID="fortran_transpilation"
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OUT_ROOT="${1:?usage: expand.sh <outdir>}"
OUT_GROUP="${OUT_ROOT}/${GROUP_ID}"

# The generator imports `fparser`, which Dockerfile.jinja2 installs into the
# image's conda python (`pip3 install fparser`). Under `ch-run` the host PATH
# leaks in, so a bare `python3` can resolve to an interpreter WITHOUT fparser.
# Prefer an explicit PYTHON, else the conda interpreter the image ships with,
# else fall back to python3.
if [[ -n "${PYTHON:-}" ]]; then
  :
elif [[ -x /opt/conda/bin/python3 ]]; then
  PYTHON=/opt/conda/bin/python3
else
  PYTHON=python3
fi

rm -rf "${OUT_GROUP}"
mkdir -p "${OUT_GROUP}"

# Group-level files.
cp "${SRC_DIR}/group.yaml" "${OUT_GROUP}/group.yaml"
cp "${SRC_DIR}/Dockerfile.jinja2" "${OUT_GROUP}/Dockerfile.jinja2"
cp "${SRC_DIR}/group_prompt.md" "${OUT_GROUP}/group_prompt.md"

# The generator anchors its paths to the directory it lives in
# (TASK_GROUP_DIR = Path(__file__).resolve().parent), and writes the generated
# linpack-<routine>/ task dirs alongside itself. So stage the corpus + the two
# generator scripts into the OUT group dir and run them there; the generated
# tasks land directly in the expanded group.
cp -r "${SRC_DIR}/linpack" "${OUT_GROUP}/linpack"
cp "${SRC_DIR}/generate_fortran_tasks.py" "${OUT_GROUP}/generate_fortran_tasks.py"
cp "${SRC_DIR}/populate_phase1_oracles.py" "${OUT_GROUP}/populate_phase1_oracles.py"

"${PYTHON}" "${OUT_GROUP}/generate_fortran_tasks.py" --phase1 --force
"${PYTHON}" "${OUT_GROUP}/populate_phase1_oracles.py"

# The corpus and generator scripts are build inputs, not part of the shipped
# task group; drop them from the expanded output so it contains only group
# metadata and the generated task dirs.
rm -rf "${OUT_GROUP}/linpack"
rm -f "${OUT_GROUP}/generate_fortran_tasks.py" "${OUT_GROUP}/populate_phase1_oracles.py"
find "${OUT_GROUP}" -name '__pycache__' -type d -prune -exec rm -rf {} +

echo "expanded ${GROUP_ID} -> ${OUT_GROUP}"
