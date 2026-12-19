import std/[os, osproc, sets, strutils, tables, tempfiles, unittest]

import basic/[context, gitops, nimblecontext, pkgurls, reporters]
import dependencies, depgraphs
from integration_test_utils import withDir

const
  RemoteBase = "https://example.invalid/owner/"
  MissingCommit = "ffffffffffffffffffffffffffffffffffffffff"
  SharedLib = "\nfeature \"sharedlib\":\n  requires \"libdep >= 1.0.0\"\n"

proc git(repo: string; args: varargs[string]): string {.discardable.} =
  let cmd = "git -C " & quoteShell(repo) & " " & quoteShellCommand(args)
  let (output, status) = execCmdEx(cmd)
  doAssert status == 0, cmd & "\n" & output
  result = output.strip()

template withGitTrace(file: string; body: untyped) =
  let oldTrace = getEnv("GIT_TRACE")
  let hadTrace = existsEnv("GIT_TRACE")
  putEnv("GIT_TRACE", file)
  try:
    body
  finally:
    if hadTrace: putEnv("GIT_TRACE", oldTrace)
    else: delEnv("GIT_TRACE")

proc initRepo(repo: string) =
  createDir(repo)
  git(repo, "init", "-b", "main")
  git(repo, "config", "user.name", "Atlas Test")
  git(repo, "config", "user.email", "atlas@example.invalid")

proc commitManifest(repo, name, contents: string) =
  writeFile(repo / (name & ".nimble"), contents)
  git(repo, "add", name & ".nimble")
  git(repo, "-c", "commit.gpgSign=false", "commit", "-m", "Update " & name)

proc resolve(workspace, requirements: string; flags: set[Flag] = {}): DepGraph =
  createDir(workspace)
  withDir workspace:
    writeFile("fixture.nimble", "version = \"0.1.0\"\n" & requirements)
    setContext(AtlasContext(depsDir: Path"deps", defaultAlgo: SemVer, flags: flags + {NoExec}))
    project(Path(workspace))
    context().features.incl "sharedlib"
    resetAtlasReporter()
    setAtlasNoColors(true)
    setAtlasVerbosity(Warning)

    var nc = createUnfilledNimbleContext()
    for name in ["appdep", "libdep"]:
      nc.put(name, nc.createUrl(RemoteBase & name))
    result = loadWorkspace(project(), nc, AllReleases, DoClone, doSolve = true)

suite "explicit commits absent from a normal clone":
  let tmp = createTempDir("atlas-missing-commit-", "")
  defer: removeDir(tmp)
  let remotes = tmp / "remotes"
  let app = remotes / "appdep"
  let lib = remotes / "libdep"
  initRepo(lib)
  commitManifest(lib, "libdep", "version = \"1.0.0\"\n")
  git(lib, "tag", "v1.0.0")
  git(lib, "checkout", "--detach")
  commitManifest(lib, "libdep", "version = \"0.9.0\"\n")
  let pullCommit = git(lib, "rev-parse", "HEAD")
  git(lib, "update-ref", "refs/pull/21/head", pullCommit)
  git(lib, "checkout", "main")

  initRepo(app)
  commitManifest(app, "appdep", "version = \"1.0.0\"\n" &
    "feature \"legacy\":\n  requires \"libdep#" & MissingCommit & "\"\n")
  git(app, "tag", "v1.0.0")
  commitManifest(app, "appdep", "version = \"2.0.0\"\n")
  git(app, "tag", "v2.0.0")

  let localRemotes = toWindowsFileUrl("file://" & remotes & "/")
  putEnv("GIT_CONFIG_COUNT", "1")
  putEnv("GIT_CONFIG_KEY_0", "url." & localRemotes & ".insteadOf")
  putEnv("GIT_CONFIG_VALUE_0", RemoteBase)

  test "an inactive historical feature cannot fail a valid install":
    let graph = resolve(tmp / "inactive", "requires \"appdep >= 1.0.0\"\n" & SharedLib)
    check graph.root.active
    if graph.root.active:
      discard graph.activateGraph()
    check atlasErrors() == 0
    for url, pkg in graph.pkgs:
      require pkg.active
      case url.shortName
      of "appdep": check $pkg.activeVersion.version == "2.0.0"
      of "libdep": check $pkg.activeVersion.version == "1.0.0"
      else: discard

  test "an active feature reports the unsatisfied package and full commit":
    let graph = resolve(tmp / "unavailable",
      "requires \"appdep == 1.0.0 [legacy]\"\n" & SharedLib)
    check not graph.root.active
    check atlasErrors() == 1
    let conflict = graph.findDependencyConflict().join("\n")
    check "feature legacy requires libdep #" & MissingCommit in conflict

  test "an active pin can fetch a commit advertised outside branches and tags":
    let graph = resolve(tmp / "available", "requires \"libdep#" & pullCommit & "\"\n")
    check graph.root.active
    if graph.root.active:
      discard graph.activateGraph()
      check git(tmp / "available" / "deps" / "libdep", "rev-parse", "HEAD") == pullCommit
    check atlasErrors() == 0

  test "unavailable branch requirements share a remote heads fetch":
    setContext(AtlasContext())
    let url = RemoteBase & "libdep"
    let remote = remoteNameFromGitUrl(url)
    let checkout = tmp / "branch-lookup"
    git(tmp, "clone", "--no-tags", "--origin", remote, url, checkout)
    git(checkout, "remote", "add", "origin", url)
    git(lib, "branch", "newly-published", pullCommit)

    let trace = tmp / "branch-lookup.trace"
    withGitTrace trace:
      let checkoutPath = Path(checkout)
      for branch in [Version"#missing-one", Version"#missing-two", Version"#missing-one"]:
        let tag = expandSpecial(checkoutPath, vtag = VersionTag(v: branch),
          errorReportLevel = Debug)
        check tag.commit.isEmpty()
      let published = expandSpecial(checkoutPath, vtag = VersionTag(v: Version"#newly-published"),
        errorReportLevel = Debug)
      check published.commit.h == pullCommit
    check readFile(trace).count("built-in: git fetch ") == 1

  test "a failed branch fetch can be retried during the same command":
    setContext(AtlasContext())
    let url = RemoteBase & "libdep"
    let remote = remoteNameFromGitUrl(url)
    let checkout = tmp / "branch-retry"
    git(tmp, "clone", "--no-tags", "--origin", remote, url, checkout)
    git(checkout, "remote", "add", "origin", url)
    git(lib, "branch", "retry-branch", pullCommit)
    defer: git(lib, "branch", "-D", "retry-branch")
    let branch = VersionTag(v: Version"#retry-branch")
    git(checkout, "remote", "set-url", remote, url & "-offline")
    let failed = expandSpecial(Path(checkout), vtag = branch, errorReportLevel = Debug)
    check failed.commit.isEmpty()
    git(checkout, "remote", "set-url", remote, url)
    let retried = expandSpecial(Path(checkout), vtag = branch, errorReportLevel = Debug)
    check retried.commit.h == pullCommit

    # A persistently unavailable remote gets at most one retry per command.
    setContext(AtlasContext())
    git(checkout, "remote", "set-url", remote, url & "-offline")
    let trace = tmp / "offline.trace"
    withGitTrace trace:
      for version in [Version"#missing-a", Version"#missing-b", Version"#missing-c"]:
        let tag = expandSpecial(Path(checkout), vtag = VersionTag(v: version),
          errorReportLevel = Debug)
        check tag.commit.isEmpty()
    check readFile(trace).count("built-in: git fetch ") == 2

  test "full clones download tags in one request and shallow clones fetch them separately":
    git(lib, "-c", "tag.gpgSign=false", "tag", "-am", "Old release", "v0.9.0", pullCommit)
    let remote = remoteNameFromGitUrl(RemoteBase & "libdep")
    for flags in [{}, {ParallelClones}, {ShallowClones}, {ParallelClones, ShallowClones}]:
      let workspace = createTempDir("clone-", "", tmp)
      let trace = workspace & ".trace"
      withGitTrace trace:
        let graph = resolve(workspace,
          "requires \"libdep == 0.9.0\"\nrequires \"appdep == 2.0.0\"\n", flags)
        check graph.root.active
        check atlasErrors() == 0
      let checkout = workspace / "deps" / "libdep"
      check git(checkout, "config", "--local", "remote." & remote & ".atlasTagMirror") == "true"
      let tag = "refs/atlas/tags/" & remote & "/v0.9.0^{commit}"
      check git(checkout, "rev-parse", tag) == pullCommit
      check git(checkout, "tag", "-l") == ""
      check "refs/atlas" notin git(checkout, "config", "--get-all", "remote." & remote & ".fetch")
      var fetches = 0
      for line in lines(trace):
        if "built-in: git fetch " in line and "+refs/tags/*:" in line:
          inc fetches
      check fetches == (if ShallowClones in flags: 2 else: 0)
