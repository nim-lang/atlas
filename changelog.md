# Atlas changelog

## 0.17.5

- A root `requires "pkg#commit"` can override transitive version requirements
  and commit pins for that package. Atlas reports each bypassed requirement
  with the selected commit.
- Branch and tag names take precedence over abbreviated commit hashes. Atlas
  warns on a name collision and rejects ambiguous commit abbreviations.

## 0.17.4

- `atlas install -U` installs using the available dependency refs first.
  If the install fails, Atlas refreshes the package index and dependency
  repositories, then retries once in the same process.

## 0.17.3

- Full dependency clones now download release tags during the clone, saving
  one Git request per repository. Shallow clones fetch tags in a separate
  batch using the same worker limit, six by default.
- `atlas update` and `atlas install -u` now fetch branches and tags together
  in one request per remote. Atlas prunes deleted refs from its private
  mirrors under `refs/atlas/heads/<remote>/` and `refs/atlas/tags/<remote>/`,
  then updates remote-tracking branches locally. It preserves local branches,
  ordinary Git tags, and remote-tracking branches deleted upstream. Local
  synchronization also works when Git hides these refs from other clients.
- When a required branch is missing locally, Atlas reuses one successful
  branch fetch per dependency remote per command, including an `install -u`
  refresh. If an on-demand fetch fails, a later lookup can retry it once.
- Atlas warns once per command for each package missing from the package
  database, even across different manifests and revisions. Use
  `--verbosity:debug` to see which manifests reference it.

## 0.17.2

- `--keepFeatures` drops saved feature defines for dependencies that are
  no longer in the resolved graph. Explicitly requesting a feature from
  an absent package still reports an error.
- Atlas tries to fetch missing commits by their full Git hash. An unavailable
  commit only rules out releases or features that require it. If the commit
  is mandatory, the conflict report includes the package and hash.
- `atlas update` tracks moved and deleted release tags in a private Git
  mirror, preserving local tags and branches.
- `atlas link --only ../project` links just that project and resolves its
  dependencies in the current workspace. The linked project no longer
  needs a prior install when using `--only`.
- Atlas prints identical notices and warnings once per command. Parallel
  updates summarize completed fetches and report individual failures.
- Added a Nix flake for `atlas` and `atlas-run` under `packaging/nix`.

## 0.17.1

- `--allFeatures` enables all features declared by the root package only.
  To enable a dependency feature, use `--feature=somelib.testing` or
  `requires "somelib[testing]"`.
- CLI help now groups command-specific options under their commands.

## 0.17.0

- Fixed version requirements joined with `&`. Atlas checks both bounds in
  either order, including combinations with `^=` and `~=`, and rejects
  incomplete requirements and trailing text.
- Unqualified feature requests such as `--feature=testing` apply only to
  the root package. Use `--feature=somelib.testing` for a dependency.
- Atlas stores paths inside the workspace relative to its root in
  `atlas.active.json`, so the activation cache survives a workspace move.
  Existing caches with absolute paths still load.
- If the HTTPS package index download fails, Atlas falls back to a shallow
  Git checkout in `deps/.packages` and reuses it on later refreshes.
  Atlas migrates an existing `deps/_packages` checkout when the new path
  is free. Windows and systems without `gzip` request an uncompressed index.
- `atlas-run tests --backend:ic` defaults to one test job and a shared
  compiler cache. It detects `std/unittest` failures even when the test
  exits successfully. Use `--jobs`, `--cache-mode`, `--nimcache`, and
  `--unittest-failures` to override the defaults.
