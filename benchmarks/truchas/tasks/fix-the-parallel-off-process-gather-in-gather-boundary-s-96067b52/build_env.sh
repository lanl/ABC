#!/bin/bash
# The container image already provides gcc-11/gfortran-11, Open MPI, CMake and Ninja.
set -euo pipefail
export OMPI_CC=gcc-11 OMPI_FC=gfortran-11 OMPI_CXX=g++-11
command -v mpifort >/dev/null && command -v mpirun >/dev/null && command -v cmake >/dev/null
exit 0
