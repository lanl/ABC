#!/bin/bash
# The container image already provides Python 3 with numpy and h5py, and the
# Truchas toolchain under /opt. Nothing further needs to be prepared.
set -euo pipefail
python3 -c "import numpy, h5py" >/dev/null 2>&1 || echo "warning: numpy/h5py not importable" >&2
exit 0
