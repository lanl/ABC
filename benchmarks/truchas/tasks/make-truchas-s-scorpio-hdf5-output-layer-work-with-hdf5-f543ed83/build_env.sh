#!/bin/bash
# The image already provides the compilers, MPI, CMake/Ninja and the prebuilt
# TPL stack (including HDF5 1.14) under /opt/truchas-tpl. Nothing to install.
set -euo pipefail
test -d "${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}" || { echo "TPL dir missing" >&2; exit 1; }
exit 0
