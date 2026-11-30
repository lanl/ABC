# CI and Documentation Checks

ABC Runner is consumed from this monorepo, not a package registry. The release
checkout intentionally contains no organization-specific CI configuration.
Configure your CI runner to install the sibling engine first:

```bash
cd abc-runner
pip install -e ../automaton
pip install -e '.[dev,docs]'
python -m pytest tests
mkdocs build --strict
```

Without installing the local components, run tests from `abc-runner` with:

```bash
PYTHONPATH=../automaton:. python -m pytest tests
```

`docs/scripts/setup-docs-env.sh` checks for the sibling `../automaton` component
before creating its conda environment and installs it for API imports. It does
not fetch repositories or initialize submodules. Documentation uses the Python
package `abc_runner`; the public command is `abc-runner`.

Runtime assets (`harnesses/`, `containers/`, and bundled `tasks/smoke_test/`)
are resolved from the component checkout. `ABC_RUNNER_PACKAGE_ROOT` can override
the runtime asset root. Other task groups are installed separately using
`abc-runner install <archive-or-directory>`; tests do not generate datasets or
build container images.

Use provider `cert` settings or standard CA-bundle environment variables for
private endpoints. No private credentials, internal service URLs, or custom CA
files are assumed by the release checkout.
