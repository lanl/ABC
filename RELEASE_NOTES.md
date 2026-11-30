# Public source snapshot

This import prepares the four components for a single public repository without
importing their previous Git histories. The original source checkouts are not
modified. The GitHub README's release-approval statement and copyright notices
are retained.

## Naming

| Component | Distribution / command | Python import |
| --- | --- | --- |
| Agent engine | `automaton` (library only) | `automaton` |
| Benchmark suite | `abc-runner` | `abc_runner` |
| Mining tools | `abc-mine` | `abc_mine` |
| CI launcher | `abc-ci` command (see launcher packaging) | `abc_ci_launcher` |

Underscores are used for Python imports, avoiding a collision with Python's
standard-library `abc` module. The renamed configuration paths, environment
variables, and commands are a breaking change; consult each component's guide.

## Source provenance

The snapshots are synced from these internal source revisions.

| Original component | Source revision |
| --- | --- |
| Automaton | `ba88696e38f0d499aad900fd1468bf4dab56cfda` |
| Benchmark suite | `7004f14ebe365e52c6da4b1770fc12e92b241d2f` |
| CI tooling | `6b07f869f90c374c1521dce176b42e17a80ed969` |
| Mining tools | `9c0fb21f34ce245f8427eeec388db13b61b28ebf` |

Examples use configurable or placeholder provider endpoints and paths. Supply
credentials through environment variables or your CI secret store. Do not commit
your local runtime configuration.

## Before publication

- Review the final diff against the approved scope.
- Review your own pipeline, runner isolation, credentials, and storage settings.
- Exercise a real containerized benchmark and a deployment on the intended host;
  unit tests do not validate a site's Charliecloud or Slurm configuration.

No original repository history is needed to install or run this checkout.

## Preparation validation

The renamed source snapshot was checked with Python 3.14:

| Component | Unit tests |
| --- | --- |
| Automaton | 110 passed, 1 skipped |
| ABC Runner | 154 passed |
| ABC Mine | 520 passed |
| ABC CI (launcher and report renderer) | 29 passed |

All four MkDocs sites build with `--strict`; they are published together to
GitHub Pages at <https://lanl.github.io/ABC/> by `.github/workflows/docs.yml`. Editable package installation and the
renamed command help were checked; benchmark task discovery and configuration
initialization were exercised using an isolated temporary home directory.
The release scan found no matches for the checked common credential patterns or
the original internal endpoint/path patterns; this is not a comprehensive secret
audit. No live agent, container build, model request, GitLab deployment, or Slurm
allocation was run as part of these checks.
