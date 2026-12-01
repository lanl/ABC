# Standalone build-time ("expand") container for the fortran_transpilation group.
#
# This is INTENTIONALLY separate from Dockerfile.jinja2. Dockerfile.jinja2 is the
# *runtime* container template that abc-runner renders (filling {{ parent_image }})
# when an agent actually RUNS a task. This file, by contrast, is a fully
# self-contained image used only to EXPAND the group -- i.e. to run
# generate_fortran_tasks.py + populate_phase1_oracles.py, which need fparser,
# gfortran, libblas and the Rust toolchain. It deliberately does NOT depend on
# abc-runner or automaton: `expand.sh` imports none of them.
#
# Build (charliecloud):
#   ch-image build -t fortran_expand -f fortran_transpilation/expand.Dockerfile .
# then run expand inside it via ch-run (see the top-level README.md).
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        gfortran \
        libblas-dev \
        python3 \
        python3-pip \
    && rm -rf /var/lib/apt/lists/*

# fparser is the only third-party Python dependency of the generators.
RUN pip3 install --no-cache-dir fparser==0.0.6

# Rust toolchain via rustup (populate_phase1_oracles.py / generated tasks build
# and run the Rust reference + solution).
ENV RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo \
    RUSTUP_TOOLCHAIN=stable \
    PATH=/opt/cargo/bin:/usr/local/bin:/usr/bin:/bin
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --default-toolchain stable --profile minimal \
    && ln -sf "${CARGO_HOME}/bin/rustc" /usr/local/bin/rustc \
    && ln -sf "${CARGO_HOME}/bin/cargo" /usr/local/bin/cargo \
    && rustc --version && cargo --version

# The expand scripts resolve PYTHON in this order: $PYTHON, /opt/conda/bin/python3,
# then python3. This image has no conda, so plain python3 (with fparser) is used;
# Pass PYTHON=python3 explicitly to be unambiguous (see the top-level README.md).
WORKDIR /repo
