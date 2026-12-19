import std/[options, os, osproc, sequtils, strutils, tempfiles, unittest]

import basic/[context, gitops, gitprogresspool, pkgurls, reporters, versions]

const RemoteUrl = "https://example.invalid/review/sample"

proc git(repo: string; args: varargs[string]): string {.discardable.} =
  let command = "git -C " & quoteShell(repo) & " " & quoteShellCommand(args)
  let (output, status) = execCmdEx(command)
  doAssert status == 0, command & "\n" & output
  result = output.strip()

proc refresh(repo, remote: string; parallel: bool) =
  if parallel:
    let commands = repoUpdateCommands(Path(repo), remote)
    let jobs = [GitProgressJob(label: "sample", command: "git", args: commands[0],
      followUpArgs: commands[1..^1], workingDir: repo)]
    let updated = runGitProgressJobs(jobs, showProgress = false)
    doAssert updated[0].exitCode == 0, updated[0].output
  else:
    updateRepo(Path(repo))

suite "Atlas tag mirrors":
  for parallel in [false, true]:
    test "refresh tags without changing user refs (parallel=" & $parallel & ")":
      setContext(AtlasContext())
      let root = createTempDir("atlas-tag-mirror-", "")
      defer: removeDir(root)
      let origin = root / "remotes" / "sample"
      let checkout = root / "checkout"
      createDir(origin)
      git(origin, "init", "-b", "trunk")
      git(origin, "config", "user.name", "Atlas Test")
      git(origin, "config", "user.email", "atlas@example.invalid")
      git(origin, "-c", "commit.gpgSign=false", "commit", "--allow-empty", "-m", "First")
      let firstCommit = git(origin, "rev-parse", "HEAD")
      git(origin, "tag", "v1.0.0")
      git(origin, "tag", "v2.0.0")
      git(origin, "branch", "retired")
      git(origin, "-c", "commit.gpgSign=false", "commit", "--allow-empty", "-m", "Second")
      let secondCommit = git(origin, "rev-parse", "HEAD")
      git(origin, "branch", "tags/v1.0.0")

      git(root, "clone", "--no-tags", origin, checkout)
      git(checkout, "remote", "set-url", "origin", RemoteUrl)
      let localRemotes = toWindowsFileUrl("file://" & (root / "remotes") & "/")
      putEnv("GIT_CONFIG_COUNT", "1")
      putEnv("GIT_CONFIG_KEY_0", "url." & localRemotes & ".insteadOf")
      putEnv("GIT_CONFIG_VALUE_0", "https://example.invalid/review/")

      # A legacy clone's local tag can coexist with the Atlas mirror.
      git(checkout, "tag", "v1.0.0", firstCommit)
      git(checkout, "tag", "v9.0.0", firstCommit)
      git(checkout, "branch", "personal", firstCommit)
      git(checkout, "config", "fetch.prune", "true")
      git(checkout, "config", "fetch.pruneTags", "true")
      let remote = resolveRemoteName(Path(checkout))
      require remote == remoteNameFromGitUrl(RemoteUrl)
      let tagPrefix = "refs/atlas/tags/" & remote & "/"
      let retiredBranch = "refs/remotes/" & remote & "/retired"
      let repoPath = Path(checkout)
      let headBefore = git(checkout, "rev-parse", "HEAD")

      refresh(checkout, remote, parallel)
      check resolveRemoteTipRef(repoPath, remote) == remote & "/HEAD"
      check git(checkout, "rev-parse", tagPrefix & "v1.0.0") == firstCommit
      check git(checkout, "rev-parse", "refs/atlas/tags/origin/v1.0.0") == firstCommit
      let originalSnapshot = tagRefsSnapshot(loadRepoMetadata(repoPath))

      # The local copy must work even when upload-pack hides the source refs.
      git(checkout, "config", "uploadpack.hideRefs", "refs/atlas")
      git(checkout, "config", "transfer.hideRefs", "refs/remotes")
      git(origin, "tag", "-d", "v1.0.0")
      git(origin, "tag", "-f", "v2.0.0", secondCommit)
      git(origin, "-c", "tag.gpgSign=false", "tag", "-am", "Third release", "v3.0.0", firstCommit)
      git(origin, "branch", "-D", "retired")
      git(origin, "-c", "commit.gpgSign=false", "commit", "--allow-empty", "-m", "Third")
      let thirdCommit = git(origin, "rev-parse", "HEAD")
      git(origin, "branch", "feature/new", thirdCommit)
      check hasNewTags(repoPath) == some((outdated: true, newTags: 2))
      block:
        let trace = root / "refresh.trace"
        let oldTrace = getEnv("GIT_TRACE")
        let hadTrace = existsEnv("GIT_TRACE")
        putEnv("GIT_TRACE", trace)
        defer:
          if hadTrace: putEnv("GIT_TRACE", oldTrace)
          else: delEnv("GIT_TRACE")
        refresh(checkout, remote, parallel)
        var fetches = 0
        for line in lines(trace):
          if "built-in: git fetch " in line and
              ("+refs/tags/*:" in line or "+refs/heads/*:" in line):
            check "+refs/tags/*:" in line and "+refs/heads/*:" in line
            inc fetches
        check fetches == 1
      check git(checkout, "rev-parse", "refs/remotes/" & remote & "/trunk") == thirdCommit
      check git(checkout, "rev-parse", "refs/remotes/" & remote & "/feature/new") == thirdCommit
      check git(checkout, "rev-parse", "refs/remotes/origin/feature/new") == thirdCommit
      check git(checkout, "rev-parse", "refs/atlas/tags/origin/v2.0.0") == secondCommit
      check git(checkout, "ls-remote", ".", "refs/atlas/*", "refs/remotes/*") == ""
      check git(checkout, "for-each-ref", "--format=%(refname)",
                "refs/atlas/heads/" & remote & "/retired") == ""

      check git(checkout, "for-each-ref", "--format=%(refname)", tagPrefix & "v1.0.0") == ""
      check git(checkout, "rev-parse", tagPrefix & "v2.0.0") == secondCommit
      check git(checkout, "rev-parse", tagPrefix & "v3.0.0^{commit}") == firstCommit
      check collectTaggedVersions(repoPath).mapIt($it.version) == @["3.0.0", "2.0.0"]
      check tagRefsSnapshot(loadRepoMetadata(repoPath)) != originalSnapshot
      check hasNewTags(repoPath) == some((outdated: false, newTags: 0))
      check expandSpecial(repoPath, vtag = VersionTag(v: Version"#v3.0.0"),
                          errorReportLevel = Debug).commit.h == firstCommit
      check expandSpecial(repoPath, vtag = VersionTag(v: Version"#v1.0.0"),
                          errorReportLevel = Debug).commit.isEmpty()

      git(origin, "tag", "-d", "v2.0.0", "v3.0.0")
      refresh(checkout, remote, parallel)
      check collectTaggedVersions(repoPath).len == 0
      check tagRefsSnapshot(loadRepoMetadata(repoPath)) == ""
      check git(checkout, "for-each-ref", "--format=%(refname)", "refs/atlas/tags/origin") == ""

      check git(checkout, "rev-parse", "refs/tags/v1.0.0") == firstCommit
      check git(checkout, "rev-parse", "refs/tags/v9.0.0") == firstCommit
      check git(checkout, "rev-parse", "refs/heads/personal") == firstCommit
      check git(checkout, "rev-parse", retiredBranch) == firstCommit
      check git(checkout, "rev-parse", "refs/remotes/" & remote & "/tags/v1.0.0") ==
        secondCommit
      check git(checkout, "config", "branch.trunk.remote") == "origin"
      check git(checkout, "symbolic-ref", "--short", "HEAD") == "trunk"
      check git(checkout, "rev-parse", "HEAD") == headBefore
