# Atlas Package Cloner

Atlas is a simple package cloner tool. It manages project dependencies in an isolated `deps/` directory.

Atlas is compatible with Nimble in the sense that it supports the Nimble
file format.


## Concepts

Atlas uses two main concepts:

1. Projects
2. Dependencies

### Projects

A project is a directory that has a file `atlas.config` inside it. Use `atlas init`
to create a project out of the current working directory.

Projects can share dependencies and be developed locally by using the `link` command. This creates `nimble-link` files that allow projects to share their dependencies.

The project structure looks like this:

```
  $project / project.nimble
  $project / nim.cfg
  $project / other main project files...
  $project / deps / atlas.config
  $project / deps / dependency-A
  $project / deps / dependency-B
  $project / deps / dependency-C.nimble-link (for linked projects)
```

The deps directory can be set via `--deps=DIR` during `atlas init`.


### Dependencies

Inside a project there is a `deps` directory where your dependencies are kept. It is
easy to move a dependency one level up and out of the `deps` directory, turning it into a project.
Likewise, you can move a project to the `deps` directory, turning it into a dependency.

The only distinction between a project and a dependency is its location. For dependency resolution
a project always has a higher priority than a dependency.

### Version constraints and root pins

Atlas accepts Nimble's exact versions and comparison operators (`==`, `>`, `>=`,
`<`, `<=`), plus the compatible-version operators `^=` and `~=`. For example,
`^= 1.2.3` means `>= 1.2.3 & < 2.0.0`, while `~= 1.2.3` means
`>= 1.2.3 & < 1.3.0`. For zero-major versions, `^= 0.4.1` stops before `0.5.0`
and `^= 0.0.3` stops before `0.0.4`, while `~= 0.0.3` stops before `0.1.0`.
Both `^= 0.2.3` and `~= 0.2.3` mean `>= 0.2.3 & < 0.3.0`. Nimble's shorter
tilde form `~= 0.4` stops before `1.0.0`.

Two requirements can be joined with `&`, using any supported version operator
on either side, in either order:

```nim
requires "example < 2.0 & >= 1.0"
requires "another ^= 1.2.3 & < 1.5.0"
```

Both sides must match. As in Nimble, at most one explicit `&` is allowed in each
requirement string. Missing bounds and unparsed trailing text are errors. Atlas
also retains its comma separator (`>= 1.0, < 2.0`), single `=` alias, and `*`
for any version.

The *root project* is your application or library; *transitive dependencies* are
the dependencies requested by its dependencies.

What gets selected:

- Atlas chooses one release of each required package that satisfies the applicable
  requirements.
- Only the selected release's dependencies apply. Reading an older manifest does
  not activate its dependencies or combine them with a newer release's requirements.
- Feature dependencies apply only when their feature is enabled.

When your root pin wins:

- If your `.nimble` file has `requires "siwin#6e37ac8"`, Atlas uses that commit for
  transitive version constraints, explicit commit pins, and `#head` requests
  for the same package. Use a full commit hash or a unique abbreviation of
  at least four hexadecimal digits.
- If a branch or tag has the same name as a short hash, Atlas warns and uses
  the named ref. Use the full hash to select the commit. If a short hash
  matches multiple commits and has no matching named ref, use a longer hash.
- Atlas warns when the chosen commit bypasses a requirement from a selected
  dependency or feature.
- A pin in an enabled root feature works the same way. A disabled feature's pin
  has no effect.

What still has to agree:

- Atlas checks root requirements and transitive branches and tags against the chosen commit.
  This includes refs discovered in untagged commits, regardless of root requirement order.
- Two incompatible root requirements still conflict, including a root commit pin
  paired with a root `#head` that points elsewhere.
- A commit pin means that exact commit, not any later commit containing it.
- If a full commit hash is missing locally, Atlas tries to fetch it by hash.
  An unavailable commit rules out the releases or enabled features that
  require it. If the requirement is mandatory, Atlas reports the conflict
  with the package and commit hash.

When requirements conflict:

- Atlas reports the incompatible requirements and the packages or features that
  requested them where it can identify the cause.
- Lazy loading normally follows the selected releases. If a solve fails, Atlas
  may load more reachable metadata: a dependency can introduce a previously
  unknown commit candidate. These retries follow each release's version bounds,
  rather than treating all historical dependencies as one combined requirement.
- For more complex conflicts, Atlas lists root requirements and matching loaded
  releases. Use `--verbosity:debug` for release-level details.
- If resolution fails, Atlas leaves the existing `nim.cfg` untouched and skips
  dependency activation and build steps. Commands that record errors finish with
  an error summary, repeating up to five recent errors so the failure stays visible.
- Every command ends with a clear success or failure footer. The footer remains
  visible at error-only verbosity.
- Atlas prints identical notices and warnings once per command. Parallel
  updates summarize completed fetches and report individual failures.


## No magic

Atlas works by managing two files for you, the `project.nimble` file and the `nim.cfg` file. You can
edit these manually too, Atlas doesn't touch what should be left untouched.


## How it works

Atlas uses git commits internally; version requirements are translated
to git commits via git tags and a fallback of searching Nimble file commits.
When Atlas identifies an untagged commit after a Nimble version bump, it shows
the number of intervening commits as SemVer build metadata. For example, the
fifth commit after version `1.2.3` is displayed as `1.2.3+5@abcdef12`. Build
metadata does not change SemVer precedence, so it still satisfies requirements
for `1.2.3` while making the checkout's distance from the version bump visible.
This display is also used when a `#head` requirement selects that commit; the
resolved version is shown once with a trailing `^`, rather than as a separate
`#head` release. An explicit commit requirement uses the same nearest-version
display and adds `[pinned]`, for example `1.2.3+5@abcdef12 [pinned]`. Commit
requirements retain their full hashes internally but are shortened to eight
characters in version-selection output.

Atlas uses URLs internally; Nimble package names are translated to URLs
via Nimble's `packages.json` file. Repository URLs identify what Atlas clones,
but package names determine dependency directory and feature names. Explicit
URLs and forge aliases derive that name from the `.nimble` filename after
checkout. For example, a `nim-markdown` repository containing `markdown.nimble`
uses `deps/markdown` and `features.markdown.*`.

Unofficial URLs, including forks, use a name triplet of the form
`projectName.author.host` when Atlas must disambiguate packages with the same
name. For example, Atlas would be `atlas.nim-lang.github.com`. Packages can be
added using `nameOverrides` in `atlas.config`, which adds a new name-to-URL
mapping.
Atlas refreshes `packages.json` in `deps/.cache` from the Git checkout in
`deps/.packages` when one exists. Otherwise it downloads the index over HTTPS,
requesting an uncompressed response on Windows and on systems without `gzip`.
If the download fails, Atlas makes a shallow clone of `nim-lang/packages` in
`deps/.packages` and reuses it on later refreshes. Pass `--packagesRepo` to use
Git on the first refresh. Atlas moves an existing `deps/_packages` checkout to
`deps/.packages` when it is available.
If dependency URLs use `git://`, pass `--forceGitToHttps` to rewrite them to
`https://` before cloning.

Atlas caches parsed dependency release metadata in `deps/.cache`. Each cache
file is scoped to one package URL and is reused only while the package's remote
HEAD, local checked-out commit, fetched tag refs, and relevant
release-collection flags still match. If those inputs change, Atlas reparses
the package's Nimble files and rewrites the cache. This includes a new tag
published at an existing commit after `atlas install --update` fetches it.

Explicit commit and branch requirements are resolved separately. When a pin or
`#head` resolves to a commit already represented by a regular release, Atlas
reuses that release's metadata, including metadata loaded from cache. Ref names
are still resolved again, so a moving branch can select a new commit. For unseen
explicit commits, Atlas scans Nimble-file history to find version bases, but
calculates distances only for the requested releases.

Historical Nimble-file contents are also cached under
`deps/.cache/nimble-files-v1`, scoped to the package, subdirectory, and full Git
commit hash. This avoids repeated Git tree and file reads across installs.
Atlas still parses those contents with the current workspace's dependency
mappings and settings. New commits use separate entries, working-tree files
are read directly, and corrupt entries are rebuilt from Git. Failed Git reads
and ambiguous or missing Nimble-file selections are not cached.

In addition to full URLs and package names, Atlas supports a shorthand
**forge alias** syntax of the form `<alias>:<user>/<repo>`. The supported
aliases are:

| Alias         | Expands to               |
|---------------|--------------------------|
| `gh` / `github`   | `https://github.com/<user>/<repo>`   |
| `gl` / `gitlab`   | `https://gitlab.com/<user>/<repo>`   |
| `srht` / `sourcehut` | `https://git.sr.ht/~<user>/<repo>` |
| `cb` / `cberg` / `codeberg` | `https://codeberg.org/<user>/<repo>` |

For example:

```
atlas use gh:zedeus/nitter
atlas use gl:someuser/somepkg
atlas use srht:~someuser/somepkg
atlas use cb:someuser/somepkg
```

Forge aliases can also be used in Nimble `require` statements:

```nim
require "gh:user/repo"
require "gl:user/repo >= 1.0"
```

Atlas does not call the Nim compiler for a build, instead it creates/patches
a `nim.cfg` file for the compiler. For example:

```
############# begin Atlas config section ##########
--noNimblePath
--path:"deps/nimx"
--path:"deps/sdl2/src"
--path:"deps/opengl/src"
--path:"../linked-project/src"
--path:"../linked-project/deps/msgpack4nim/"
############# end Atlas config section   ##########
```

The version selection is deterministic, it picks up the *minimum* required
version. Thanks to this design, lock files are much less important.



## Commands

Some commonly used commands:


### Use <url> / <package name> / <forge alias>

Clone the package behind `url`, `package name`, or `forge alias` and its dependencies into
the `deps` directory and make it available for your current project.
Atlas will create or patch the files `$project.nimble` and `nim.cfg` for you so that you can simply
import the required modules.

For example:

```
  mkdir newproject
  cd newproject
  git init
  atlas use lexim
  # or using a forge alias:
  atlas use gh:zedeus/nitter
  # add `import lexim` to your example.nim file
  nim c example.nim

```


### Link <path>

Link another project into the current project to share its dependencies. This creates `nimble-link` files that allow the projects to share their dependencies.

For example:

```
  atlas link ../other-project
```

This will link the other project and make its dependencies available to your current project. The other project must be another Atlas project and have a Nimble file. Run `atlas install` in the linked project first so Atlas can create its current dependency activation cache. This is required when linking projects last installed by an older Atlas version.

The linked project will be added to this project's Nimble file if it's not already present.

Note, that the other project's `nameOverrides` and `urlOverrides` *aren't* imported. You may need to import the name-overrides to properly use the deps. This is due to the triplet-naming above.

Use `--only` to link just the given project. Atlas resolves its Nimble
requirements using the current workspace's checkouts and configuration.
The linked project can be linked before its first `atlas install`.

```
  atlas link --only ../other-project
```

### Unlink <package>

Remove a linked package from the current project, including its `nimble-link`
files, activation-cache entries, and generated `nim.cfg` paths. By default,
Atlas also removes the linked package's cached child dependencies:

```
  atlas unlink other-project
```

Children still needed by another active dependency are kept linked.

Use `--only` to remove just the named package while keeping its child
dependencies linked:

```
  atlas unlink --only other-project
```

### Use / Update <url>/<package name>

`atlas use <url|pkgname>` clones a package and its dependencies (recursively) into the project.
It also creates or patches a `nim.cfg` file with the required `--path` entries.

`atlas update [filter]` updates dependency remote refs in `deps/`, optionally filtered by package name or URL.
Atlas mirrors each dependency's origin tags in `refs/atlas/tags/<remote>/`.
It refreshes moved tags, prunes deleted tags from the mirror, and uses the
mirror for release discovery after the first successful refresh. Local
branches and ordinary Git tags are preserved.

If a `<package name>` is given instead the name is first translated into an URL
via `packages.json` or via a github search.

## When Statements

When statements provide support for boolean expressions with a subset of compile time defines. The list of defines currently supported: 

  windows, posix, linux, macosx, freebsd, openbsd, netbsd, solaris;
  amd64, x86_64, i386, arm, arm64, mips, powerpc;

If a when statement isn't supported consider using `feature` statements instead.

### Feature Statements

Features in Nimble files enable optional requirements for things different scenarios. This is useful when dealing with scenarios like testing only dependencies.

Pass `--feature=foobar` to enable a feature in the root package or
`--feature=dependency.foobar` to enable one in a dependency. Feature requests
apply to the current command. Pass `--keepFeatures` or `-k` to reuse feature
defines from the current `nim.cfg`. Atlas drops saved defines for packages absent
from the resolved dependency graph when it regenerates its section of `nim.cfg`.
An explicit feature request for an absent package still reports an error.

Pass `--allFeatures` to enable every feature declared by the root package.
Dependency features can still be requested with a qualified `--feature` flag
or through Nimble requirements such as `requires "somelib[testing]"`.

```nim
require "normallib"

feature "testing":
  require "mytestlib"
```

Features are lazily cloned by Atlas until they are specified by either a requires feature or passed from the command line.

Atlas automatically enables the root package's `dev` and `patch` features, matching
Nimble. Declare development-only dependencies with `dev:`; `patch` uses a regular
`feature "patch":` block. Feature names are scoped to the package that declares
them. Compiler defines use the Nimble package name, defaulting
to the `.nimble` filename when no name is declared. For example,
`--define:features.my_package.testing` is independent of the repository or
dependency alias name.

In Nimble files you can enable features for a a given package like so:
```nim
requires "somelib >= 1.0[testing]"
requires "anotherlib >= 2.0 [testing, async]"
```

Atlas also accepts the older `somelib[testing] >= 1.0` placement, but warns when
a version constraint follows the feature list. Move the feature list to the end
of the requirement to match Nimble's syntax.

As with Nimble, requesting a dependency feature always emits its compiler define.
The dependency does not need to declare the feature; a declaration is only needed
when activating the feature should add more package requirements.


### Search <term term2 term3 ...>

Search the package index `packages.json` for a package that contains the given terms
in its description (or name or list of tags).


### Install

Use the project's `.nimble` file to set up dependencies.

Use `atlas install -U` (or `--update-on-failure`) to try a normal install
first. On failure, Atlas refreshes the package index and dependency refs,
then retries once in the same process. Use `--verbosity:debug` to see the
first attempt's errors. Use `-u` or `--update` to refresh before installing.

Dependency repositories are cloned and updated in parallel by default, using
six workers by default. Use `--no-thread`/`-T` to process them sequentially. The legacy
`-t` option remains accepted, and `--parallel[=count]`/`-t[=count]` can still
select the worker count.

### Run Nimble tasks

Use `atlas-run` to list or run tasks from the current project's `.nimble` file:

```
atlas-run task --list
atlas-run task docs
atlas-run --project path/to/project.nimble task test -- --flag
```

Use `atlas-run build` to compile every binary declared by the project's
`.nimble` file. Arguments after `--` are passed to the Nim compiler for each
binary:

```
atlas-run build
atlas-run build --list
atlas-run build --backend:cpp
atlas-run build --backend:js
atlas-run build -- -d:release --mm:orc
```

Use `atlas-run tests` to run project tests matching `tests/t*.nim` in parallel.
Use `--backend:ic`, `--backend:cpp`, or `--backend:js` to select the Nim
compiler command; without it, tests use `nim c`. JavaScript tests are run with
`node` after compilation. The same option works with `build` and overrides the
backend from the project's `.nimble` file.
IC tests default to one test job because the compiler runs work in parallel;
use `--jobs:N` or `--jobs:auto` to override this. IC tests share a compiler
cache by default; other backends use a separate cache per test. Use
`--cache-mode:separate` or `--cache-mode:shared` to override the default, and
`--nimcache` to choose the cache root. Shared mode uses the root directly as
the compiler's cache directory. The default root is `deps/.nimcache` for all
backends. When running multiple jobs, per-test caches avoid concurrent
compilers writing to the same cache.
Some builds can exit successfully after a `std/unittest` failure. Atlas-run
can treat a standard `[FAILED]` output line as a failure; this is enabled by
default for IC and disabled for other backends. Use `--unittest-failures:on`
or `--unittest-failures:off` to override it. Custom formatters that suppress
that line cannot be detected this way, and other output using the same line
format is also treated as a failure.
Successful compiler output is hidden by default; use `--compiler-output` to
include it, and `--only-errors` to print only failed test chunks. Use
`--stream` to print output as it arrives with `--jobs:1`, or in labeled chunks
about every five seconds when tests run in parallel. `--stats` prints the
compile and run time for each test. Use `--compile-only` to compile matching
tests without running them:

Selectors are positional arguments. A selector can be a test module name,
filename, relative path, absolute path, or glob pattern; multiple selectors run
each matched file once. Selectors without a path separator select discovered
tests: `foo` matches `tests/tfoo*.nim`, and `foo.nim` matches
`tests/tfoo.nim`. Selectors with a path separator are direct project-relative
or absolute Nim files or glob patterns, so `examples/*.nim` selects those
example files directly.

Compiler flags can be provided with `NIMFLAGS` or after `--`. When both are
used, arguments after `--` are passed after `NIMFLAGS`, so they take precedence
for repeated Nim compiler options. Use one or more `--skip` options after
normal selectors to remove matching tests from the selected set.

```
atlas-run tests
atlas-run tests --jobs:4
atlas-run tests --stream
atlas-run tests --stats
atlas-run tests --backend:ic
atlas-run tests --backend:cpp
atlas-run tests --backend:js
atlas-run tests --nimcache:deps/.nimcache/atlas-run
atlas-run tests --no-shuffle
atlas-run tests --only-errors
atlas-run tests --compiler-output
atlas-run tests --compile-only
atlas-run tests --list
atlas-run tests tatlasrun
atlas-run tests --compile-only examples/*.nim
atlas-run tests t --skip integration --skip slow
NIMFLAGS="-d:release" atlas-run tests
atlas-run tests tatlasrun -- -d:release --mm:orc
```

### Update [filter]

Update every dependency that matches `filter` by name or URL. If no filter is given,
all dependencies are considered.

### Others

Run `atlas --help` for more features.

### Usage With CI

Atlas works well with CI since deps are installed in the cloned repo. Just cache the `deps/` dir.

Here's a snippet Github Actions YML:

```yml
    ... Nim setup ...

    - name: Install Latest Atlas (recommend until Nim's Atlas verision catches up in 2.2.8+)
      run: |
        nimble install 'https://github.com/nim-lang/atlas@#head'

    - name: Cache packages
      uses: actions/cache@v3
      with:
        path: deps/
        key: ${{ runner.os }}-${{ hashFiles('foo.nimble') }}

    - name: Install Deps
      run: |
        atlas install --feature=test --feature=other # etc
```

## Package Overrides

Sometimes two URLs can conflict for the same dependency shortname. For example, when a project uses a forked dependency with bug fixes. These conflicts need to be manually resolved using `pkgOverrides` in `atlas.config`. The format is package name and the selected URL:

```json
  "pkgOverrides": {
    "asynctools": "https://github.com/timotheecour/asynctools"
  },
```

When a fork is involved, Atlas treats the URL in the dependency graph as canonical and ensures a corresponding git remote exists. It uses `origin` to store the canonical URL and also adds a named remote derived from the repo/author/host (e.g. `repo.user.host`) so it can resolve branch tips and special versions (like `#branch`) against the correct fork while still allowing an “official” remote to coexist for the upstream project.

## Overrides

You can override how Atlas resolves a package name or a URL. The overrides use
a simple pattern matching language and are flexible enough to integrate private
gitlab repositories.

```json
{
  "resolver": "SemVer",
  "nameOverrides": {
    "customProject": "https://gitlab.company.com/customProject"
  },
  "urlOverrides": {
    "https://github.com/araq/ormin": "https://github.com/useMyForkInstead/ormin"
  },
  "plugins": "",
}

```

The `$` has a special meaning in a pattern:

| Syntax             | Meaning
|--------------------|--------------------------------------------------------
|``$$``              |Matches a single dollar sign.
|``$*``              |Matches until the token following the ``$*`` was found.
|                    |The match is allowed to be of 0 length.
|``$+``              |Matches until the token following the ``$+`` was found.
|                    |The match must consist of at least one char.
|``$s``              |Skips optional whitespace.

For example, here is how to override any github link:

```json
  "urlOverrides": {
    "https://github.com/$+": "https://utopia.forall/$#"
  }
```

You can use `$1` or `$#` to refer to captures.


## Virtual Nim environments

Atlas supports setting up a virtual Nim environment via the `env` command. You can
even install multiple different Nim versions into the same project.

For example:

```
atlas env 1.6.12
atlas env devel
```

For a tagged release, Atlas downloads the prebuilt binary for the current platform
from the Nim release index. If that version or platform has no binary, Atlas builds
Nim from source instead. Use `--binary` to require a binary or `--source` to always
build from source:

```
atlas env 2.2.10 --binary
atlas env 2.2.10 --source
```

Binary downloads are verified when the release index provides a checksum. Download,
checksum, and extraction failures are reported rather than falling back to a source
build. The source path uses Nim's standard `build_all.sh` script on UNIX and
`build_all.bat` on Windows. The `devel` version is always built from source, and
`atlas env devel --binary` is an error.

To build a custom Nim checkout, pass `--git-ref` with a branch, tag, commit SHA,
or explicit Git ref. This implies a source build. The environment name is local
to the workspace, so use a name without path separators. By default Atlas uses
the upstream Nim repository; pass `--git-url` to build a fork or other remote:

```
atlas env nim-develop --git-ref=devel
atlas env nim-fix --git-ref=4fcb2ea7b9be2a40b5679c1ba4d41f2bd1b2247f
atlas env my-nim --git-url=https://github.com/me/Nim.git --git-ref=fix/windows
```

`--git-url` requires `--git-ref`, and Git source selection cannot be combined
with `--binary`. Atlas resolves the requested ref to a full commit SHA, checks it
out detached, and records the URL, requested ref, and SHA under `nimEnvs` in
`atlas.config`.

In GitHub Actions, use `--github-path` to append the installed Nim `bin` directory
to the runner's `GITHUB_PATH` environment file. Nim will then be available on
`PATH` in subsequent steps of the current job:

```
atlas env 2.2.10 --binary --github-path
```

When completed, run `source deps/nim-1.6.12/activate.sh` on UNIX and `deps\nim-1.6.12\activate.bat` on Windows.


## Dependency resolution

To change the used dependency resolution mechanism, edit the `resolver` value of
your `atlas.config` file. The possible values are:

### MaxVer

The default resolution mechanism is called "MaxVer" where the highest available version is selected
that still fits the requirements.

Suppose you have a dependency called "mylibrary" with the following available versions:
1.0.0, 1.1.0, and 2.0.0. `MaxVer` selects the version 2.0.0.



### SemVer

Adhere to Semantic Versioning (SemVer) by selecting the highest version that satisfies the specified
version range. SemVer follows the format of `MAJOR.MINOR.PATCH`, where:

MAJOR version indicates incompatible changes.

MINOR version indicates backward-compatible new features.

PATCH version indicates backward-compatible bug fixes.

Consider the same "mylibrary" dependency with versions 1.0.0, 1.1.0, and 2.0.0. If you set the
resolver to `SemVer` and specify a version range requirement of `>= 1.0.0`, the highest version
that satisfies the range that does not introduce incompatible changes will be selected. In this
case, the selected version would be 1.1.0.


### MinVer

For the "mylibrary" dependency with versions 1.0.0, 1.1.0, and 2.0.0, if you set the resolver
to `MinVer` and specify multiple minimum versions, the highest version among the minimum
required versions will be selected. For example, if you specify a minimum requirement of
both `>=1.0.0` and `>=2.0.0`, the selected version would be 2.0.0.


### Resolution diagnostics

After loading releases, Atlas checks for conflicts that follow directly from
mandatory requirements before running SAT. For example, a root requirement
`siwin#abcdef` conflicts if every permitted release of another required package
needs a different Siwin commit. The error names the dependency and shows the
requirements, originating package versions, enabled features, and loaded
releases involved. An existing root pin alone is valid; unused historical
releases and disabled features do not impose requirements. Deferred dependencies
remain unknown until loaded.

For conflicts that still require SAT, Atlas prints the root requirements and
their matching loaded releases, followed by up to ten individual release
mismatches. These mismatches explain rejected candidates; they are not a minimal
set of conflicting constraints. Use `--showGraph` to inspect transitive
requirements or `--verbosity=debug` to see the remaining release mismatches.
Rejected candidates do not produce warnings during successful resolution.

The `selected:` output is sorted by dependency name, ignoring case, with each
dependency's version rows kept together.


## Reproducible builds / lockfiles

Atlas supports lockfiles for reproducible builds via its `pin` and `rep` commands.

**Notice**: Atlas helps with reproducible builds, but it is not a complete solution.
For a truely reproducible build you also need to pin the used C++ compiler, any
third party dependencies ("libc" etc.) and the version of your operating system.


### pin [atlas.lock]

`atlas pin` can be run either in the project or in a specific project. It "pins" the used
repositories to their current commit hashes.
If run in the project the entire project is "pinned" in the `atlas.lock` file.
If run in a project the project's dependencies but not the project itself is "pinned" in the
lock file.

### rep [atlas.lock]

The `rep` command replays or repeats the projects to use the pinned commit hashes. If the
projects have any "build" instructions these are performed too unless the `--noexec` switch
is used.

Before restoring files or updating repositories, Atlas checks the dependency
directories in the lockfile. If a directory is empty or points to the project
root, current directory, or deps directory, replay stops and reports the
affected dependency.

`replay` and `reproduce` are aliases for `rep`.


## Plugins

Atlas operates on a graph of dependencies. A dependency is a git project of a specific commit.
The graph and version selection algorithms are mostly programming language agnostic. Thus it is
easy to integrate foreign projects as dependencies into your project.

This is accomplished by Atlas plugins. A plugin is a NimScript snippet that can call into
external tools via `exec`.

To enable plugins, add the line `plugins="_plugins"` to your `atlas.config` file. Then create
a directory `_plugins` in your project. Every `*.nims` file inside the plugins directory is
integrated into Atlas.


### Builders

A builder is a build tool like `make` or `cmake`. What tool to use is determined by the existence
of certain files in the project's top level directory. For example, a file `CMakeLists.txt`
indicates a `cmake` based build:

```nim

builder "CMakeLists.txt":
  mkDir "build"
  withDir "build":
    exec "cmake .."
    exec "cmake --build . --config Release"

```

Save this as `_plugins/cmake.nims`. Then every dependency that contains a `CMakeLists.txt` file
will be build with `cmake`.

**Note**: To disable any kind of action that might run arbitrary code, use the `--noexec` switch.
