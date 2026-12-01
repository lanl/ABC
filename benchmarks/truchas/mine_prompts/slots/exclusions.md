- **`src/packages/`** — vendored and closely-coupled third-party sources. Changes
  here are not Truchas engineering work, may carry separate licensing, and are
  often imports of upstream releases rather than authored changes.
- **Generated or imported files** — anything wholesale copied from another
  project, and mesh or reference-data binaries checked into `test/` directories.
  There is no task in regenerating a binary blob.
- **`.gitlab-ci.yml`, CI image definitions, and release/packaging metadata** —
  infrastructure specific to the project's own pipelines, not transferable as a
  coding benchmark.
- **Documentation-only commits** — changes confined to `doc/`, `README`, or
  changelogs. No deterministic check exists for prose.
- **Version-number bumps** and release-tagging commits.
