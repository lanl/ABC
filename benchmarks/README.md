# benchmarks

Benchmark **sources and generators** for [ABC Runner](../abc-runner/README.md).
Each task group is authored here in a compact form and *expanded* into a fully
abc-runner-loadable task-group tree, which is then packaged as a
`benchmarks.tar.gz` / `benchmarks.sqfs` archive (containing every group) that
`abc-runner install` consumes.

abc-runner itself ships only the tiny `smoke_test` group. The heavier groups
(currently `fortran_transpilation` and `truchas`) live here and are installed
from an archive or an expanded directory.

## Layout

```
benchmarks/
├── .gitattributes          # truchas/truchas.bundle is tracked with git-LFS
├── ci/
│   ├── expand.sh           # ci/expand.sh <group> <outdir> [args]  -> <outdir>/<group>/
│   ├── make_archives.sh    # ci/make_archives.sh <group> <expanded-root> <dist-dir>
│   └── make_combined_archive.sh  # all groups -> benchmarks.tar.gz + .sqfs
├── fortran_transpilation/
│   ├── group.yaml, Dockerfile.jinja2, group_prompt.md
│   ├── expand.sh           # generator-driven expand for this group
│   ├── expand.Dockerfile   # standalone image with the expand toolchain
│   ├── generate_fortran_tasks.py, populate_phase1_oracles.py
│   └── linpack/            # F77 source corpus (+ chk/ drivers)
└── truchas/
    ├── group.yaml, Dockerfile.jinja2, group_prompt.md
    ├── expand.sh, _expand.py   # bundle-cutoff expand for this group
    ├── manifest.jsonl      # one line per shipped task: task_id, sha, parent_sha
    ├── tasks/<task-id>/    # per-task source: prompt.md, build_env.sh, verification/
    │                       #   (NO workspace/ -- it is rebuilt by expand)
    ├── truchas.bundle      # full Truchas git history (git-LFS)
    ├── mine.yaml, mine_prompts/  # abc-mine configuration the tasks were mined with
    ├── truchas_container/  # Truchas dev-container recipe + helper scripts
    └── VERSIONS.md         # provenance pins for the container contents
```

## The expand contract

Every group exposes an executable `expand.sh` that the top-level dispatcher
calls:

```bash
ci/expand.sh <group> <outdir>
```

It must emit `<outdir>/<group>/` — a **fully expanded, abc-runner-loadable task
group directory**:

```
<outdir>/<group>/
├── group.yaml
├── Dockerfile.jinja2        # the group's runtime container-layer template
├── group_prompt.md          # optional shared prompt layer
└── <task>/                  # one per task
    ├── prompt.md
    ├── build_env.sh
    ├── workspace/           # REAL expanded files on disk
    └── verification/verify_solution.sh
```

This is exactly what abc-runner's `Task._task_dir_errors` validates. Expanding
is where the heavy content is materialized, so the expanded tree is never
committed.

### `fortran_transpilation`

28 tasks: transpile an obfuscated LINPACK Fortran 77 routine to Rust.
`expand.sh` stages the `linpack/` corpus and the two generator scripts into the
output group dir and runs them there:

- `generate_fortran_tasks.py --phase1 --force` obfuscates each phase-1 LINPACK
  F77 routine and writes `linpack-<routine>/` with `prompt.md`, `build_env.sh`,
  `workspace/{fortran_source.f,solution.rs}`, and a verification scaffold.
- `populate_phase1_oracles.py` compiles reference Fortran shared libs, snapshots
  deterministic input/output cases, and writes the hidden Rust `test_runner.rs`
  + `verify_solution.sh` into each task's `verification/`.

It needs `fparser`, `gfortran`, `libblas`, and the Rust toolchain — all present
in the standalone `expand.Dockerfile` image (and in the group's runtime
container, `Dockerfile.jinja2`). The corpus and generator scripts are build
inputs and are stripped from the expanded output.

### `truchas`

132 tasks mined from the git history of
[Truchas](https://gitlab.com/truchas/truchas), a 3-D multiphysics simulation
code for metal casting and welding. Each task asks the agent to re-implement one
real upstream commit (`sha`) starting from its parent (`parent_sha`).

The tasks were mined with ABC's [abc-mine](../abc-mine/README.md) (run id
`truchas-v1`; configuration in `truchas/mine.yaml` and `truchas/mine_prompts/`).
Only tasks whose verifier passed abc-mine's deterministic polarity check
(FAIL on the parent, PASS on the change commit) are shipped. The per-task
`prompt.md`, `build_env.sh`, and `verification/` are committed; the
multi-hundred-MB `workspace/` trees are not.

`expand.sh` (via `_expand.py`) clones `truchas.bundle` into a full-history repo
and, for every task in `manifest.jsonl`, rebuilds `workspace/` as a **git
bundle-cutoff checkout at the task's `parent_sha`** — the same procedure
abc-mine used to build the original workspaces. The result is a fresh repo on
branch `main` with a real `.git` directory and a clean working tree, and
expansion hard-fails unless:

- `HEAD == parent_sha` (the cutoff),
- `git fsck` passes,
- there is no configured remote,
- the object DB is *exactly* the set of objects reachable from the cutoff, and
- the change commit (`sha`) — i.e. any future history — is **absent**.

This last point is essential for a coding-agent benchmark: the starting
workspace contains the real history up to the cutoff and nothing after it, so
the agent cannot read the answer out of `git log`.

Expanding needs only `git`, `git-lfs` (to fetch the bundle), and Python 3.8+.
`truchas/expand.sh <outdir> [task-id ...]` can expand a subset of tasks;
`TRUCHAS_EXPAND_JOBS` (default 4) sets parallelism. The full expanded group is
about 40 GB.

The Truchas history is shipped as a single self-contained `truchas.bundle`
(the `master` history, 1633 commits) tracked with **git-LFS**. After cloning,
run `git lfs pull` before expanding truchas.

**Container.** `truchas/Dockerfile.jinja2` is the group's runtime layer: a port
of `truchas_container/Dockerfile.dev` (GCC 11, OpenMPI, CMake 3.30, the pinned
Truchas TPL stack built at `/opt/truchas-tpl` with its sources and build tree
kept under `/opt/src` and `/opt/build`, and helper scripts in
`/opt/truchas-tools`) layered on top of the abc-runner harness image. The tasks
were mined and validated in the standalone `Dockerfile.dev` image (Ubuntu
22.04); see `truchas/VERSIONS.md` for the pins.

## Building and installing locally

```bash
# fortran_transpilation (needs fparser + gfortran + libblas + rust; use the
# standalone expand image -- no abc-runner required)
ch-image build -t fortran_expand -f fortran_transpilation/expand.Dockerfile .
mkdir -p expanded
ch-run --write-fake --bind="$PWD":/repo --cd=/repo fortran_expand -- \
  bash -lc 'PYTHON=python3 bash ci/expand.sh fortran_transpilation /repo/expanded'

# truchas (needs git + git-lfs + python3; no container required to expand)
git lfs pull --include benchmarks/truchas/truchas.bundle   # from the repo root
bash ci/expand.sh truchas ./expanded

# combine every expanded group into one installable archive set
bash ci/make_combined_archive.sh ./expanded ./dist     # needs mksquashfs
```

`ci/make_combined_archive.sh <expanded-root> <dist-dir> [name]` packages *all*
expanded groups into one archive set:

- `dist/benchmarks.tar.gz` — the group dirs at the tarball root.
- `dist/benchmarks.sqfs` — a squashfs image whose root contains the group dirs.

(`ci/make_archives.sh` builds a single group's archive instead.) A single
install of either form installs *every* group it contains:

```bash
abc-runner install ./dist/benchmarks.sqfs   # or benchmarks.tar.gz, or ./expanded/<group>
abc-runner list-tasks
abc-runner run --task fortran_transpilation/linpack-sgefa --agent opencode-default
```

`abc-runner install` materializes each group into `~/.abc-runner/tasks/<group>/`.
`.sqfs` archives are mounted read-only with `squashfuse` and copied out. An
expanded tree can also be used in place with `--task-dir ./expanded`.

## Adding or regenerating truchas tasks

Mining is an authoring step, not part of expand: it requires the Truchas dev
container (`truchas/truchas_container/`, built with `build-dev-image.sh`), a
full Truchas clone, and an LLM endpoint. With abc-mine installed:

```bash
cd truchas
git clone truchas.bundle truchas-src          # or clone gitlab.com/truchas/truchas
(cd truchas_container && ./build-dev-image.sh) # then export it to containers/truchas-dev.sqfs
export LLM_BASE_URL=... LLM_MODEL=... LLM_API=... LLM_API_KEY=...
abc-mine init --config mine.yaml
abc-mine preflight --config mine.yaml --write-config
abc-mine screen --config mine.yaml   # then rank and build; see abc-mine's README
```

The build stage writes `data/<run-id>/build/{manifest.jsonl,tasks/truchas/}`.
To ship the result, copy each `status: ok` task's `prompt.md`, `build_env.sh`,
and `verification/` into `truchas/tasks/<task-id>/` (without `workspace/`),
write their `{task_id, sha, parent_sha}` rows to `truchas/manifest.jsonl`, and
regenerate `truchas.bundle` if new commits are needed
(`git -C truchas-src bundle create ../truchas.bundle master`).
