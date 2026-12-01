# Pinned Versions

These pins guarantee one Truchas baseline. Nearby revisions may work, but a dependency-changing Truchas revision requires a newly versioned image.

| Component | Immutable value | Provenance |
|---|---|---|
| Ubuntu base | `ubuntu:22.04@sha256:0e0a0fc6d18feda9db1590da249ac93e8d5abfea8f4c3c0c849ce512b5ef8982` | [Docker Hub tag metadata](https://hub.docker.com/v2/repositories/library/ubuntu/tags/22.04), OCI index published 2026-07-02 |
| Ubuntu amd64 child | `sha256:0d779ea97881505f5ef0039336ee85edba27519bdba968c284c86ee066a973c8` | Child selected from the pinned multi-architecture index on amd64 |
| Truchas baseline | Release `26.05`, commit `b90a6df5591568b43cb7bf00b434c7b556a5558d` | [Official commit](https://gitlab.com/truchas/truchas/-/commit/b90a6df5591568b43cb7bf00b434c7b556a5558d) |
| Truchas TPL | Tag `v26`, commit `794c2fef7182b065315ec770492c440fc28e048b` | [Official commit](https://gitlab.com/truchas/truchas-tpl/-/commit/794c2fef7182b065315ec770492c440fc28e048b) |
| Toolchain | Ubuntu GCC/G++/GFortran 11 | Same family used for TPLs and mounted Truchas builds |
| MPI | Ubuntu 22.04 OpenMPI | Same wrappers and ABI used for TPLs and mounted Truchas builds |
| Default image tag | `truchas-dev:ubuntu22-gcc11-tpl-794c2fef7182` | TPL commit prefix encoded in tag |

Charliecloud 0.44 rejects `FROM ubuntu:22.04@sha256:...`. To preserve both compatibility and immutability, `Dockerfile.dev` records the digest in its `FROM` comment and `build-dev-image.sh` verifies the exact OCI index and amd64 child before pre-pulling the base. A moved tag causes the build to fail.

## Compatibility Evidence

Truchas `26.05`'s [`.gitlab-ci.yml`](https://gitlab.com/truchas/truchas/-/blob/b90a6df5591568b43cb7bf00b434c7b556a5558d/.gitlab-ci.yml) selects CI image series `1.15.0`. The corresponding [CI-image revision](https://gitlab.com/truchas/ci-images/-/commit/7202b2d361e5925dbe04c79ab251f107f5146f7d) updates TPLs to `v26`, and its GFortran build checks out that tag. The `v26` annotated tag resolves to the full TPL commit above.

The release root `CMakeLists.txt` requires fVTKHDF, which `v21` does not supply. Therefore the `v21` recommendation in the release's older `BUILDING.md` is stale and must not be used for this image.

TPL `v26` is configured with parallel HDF5 and HYPRE, NetCDF-4, fVTKHDF, MUMPS/ScaLAPACK, and the other required bundled dependencies. `BUILD_MUMPS=ON` and `BUILD_PORTAGE=OFF`; mounted Truchas builds default to `USE_MUMPS=OFF` and `USE_PORTAGE=OFF`.

## Qualification

Official `26.05` compile CI used GCC 12 and MPICH. This recipe deliberately uses the requested Ubuntu 22.04 GCC 11/OpenMPI combination. It is a development correctness baseline and does not establish compatibility or performance with a LANL scheduler, PMI/PMIx stack, or high-speed fabric.
