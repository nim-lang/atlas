#
#           Atlas Package Cloner
#        (c) Copyright 2021 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

import std/[os, files, paths, osproc, options, sequtils, strutils, uri, sets, tables]
import reporters, osutils, versions, context

type
  Command* = enum
    GitClone = "git clone",
    GitConfig = "git -C $DIR config",
    GitRemoteUrl = "git -C $DIR config --get",
    GitRemotesShow = "git -C $DIR remote",
    GitRemoteAdd = "git -C $DIR remote add",
    GitRemoteSetUrl = "git -C $DIR remote set-url",
    GitRemoteRename = "git -C $DIR remote rename",
    GitDiff = "git -C $DIR diff",
    GitFetch = "git -C $DIR fetch",
    GitFetchHeads = "git -C $DIR fetch",
    GitTag = "git -C $DIR tag",
    GitTags = "git -C $DIR show-ref --tags",
    GitShowRef = "git -C $DIR show-ref",
    GitLastTaggedRef = "git -C $DIR rev-list --tags --max-count=1",
    GitDescribe = "git -C $DIR describe",
    GitRevParse = "git -C $DIR rev-parse",
    GitSymbolicRef = "git -C $DIR symbolic-ref",
    GitCheckout = "git -C $DIR checkout",
    GitSubModUpdate = "git -C $DIR submodule update --init",
    GitPush = "git -C $DIR push",
    GitPull = "git -C $DIR pull",
    GitCurrentCommit = "git -C $DIR log -n1 --format=%H"
    GitMergeBase = "git -C $DIR merge-base"
    GitRevList = "git -C $DIR rev-list"
    GitLsFiles = "git -C $DIR ls-files"
    GitLog = "git -C $DIR log --format=%H"
    GitLogLocal = "git -C $DIR log --format=%H HEAD"
    GitCurrentBranch = "git -C $DIR rev-parse --abbrev-ref HEAD"
    GitLsRemote = "git -C $DIR ls-remote --quiet --tags"
    GitShowFiles = "git -C $DIR show"
    GitListFiles = "git -C $DIR ls-tree --name-only -r"
    GitForEachRef = "git -C $DIR for-each-ref"
    GitExe = "git"

  RepoMetadata* = object
    path*: Path
    origin*: string
    isLocalOnly*: bool
    currentCommit*: CommitHash
    canonicalUrl*: string
    remoteName*: string
    remoteRef*: string
    originTip*: VersionTag

  RemoteUpdate = object
    name: string
    aliasOf: string

proc fetchRemoteTags*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): bool
proc fetchRemoteTagsByName(path: Path; remote: string; errorReportLevel: MsgKind = Warning): bool
proc resolveRemoteName*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): string
proc maybeUrlProxy*(url: Uri): Uri
proc readGitRef(path: Path; refName: string): string
proc currentGitCommit*(path: Path, errorReportLevel: MsgKind = Info): CommitHash
proc exec*(gitCmd: Command;
           path: Path;
           args: openArray[string],
           errorReportLevel: MsgKind = Error,
           subs: openArray[string] = [],
           requireRepo: bool = true,
           streamOutput: bool = false,
           ): (string, ResultCode)

proc execQuiet(gitCmd: Command;
               path: Path;
               args: openArray[string],
               subs: openArray[string] = [],
               ): (string, ResultCode) =
  result = exec(gitCmd, path, args, Debug, subs = subs)

proc resolveRemoteTipRef*(path: Path; remote: string): string =
  ## Returns a local ref to the remote's tip without querying the network.
  if remote.len == 0: return ""
  for branch in ["HEAD", "main", "master"]:
    let refName = "refs/remotes/" & remote & "/" & branch
    if readGitRef(path, refName).len > 0:
      return remote & "/" & branch

  let base = "refs/remotes/" & remote & "/"
  let (outp, status) = execQuiet(GitShowRef, path, [])
  if status != RES_OK: return ""

  var hasHead, hasMain, hasMaster = false
  for line in outp.splitLines():
    let parts = line.splitWhitespace()
    if parts.len < 2:
      continue
    let refName = parts[^1]
    if not refName.startsWith(base):
      continue
    case refName.substr(base.len)
    of "HEAD": hasHead = true
    of "main": hasMain = true
    of "master": hasMaster = true
    else: discard
  if hasHead: remote & "/HEAD"
  elif hasMain: remote & "/main"
  elif hasMaster: remote & "/master"
  else: ""

proc sameVersionAs*(tag, ver: string): bool =
  const VersionChars = {'0'..'9', '.'}

  proc safeCharAt(s: string; i: int): char {.inline.} =
    if i >= 0 and i < s.len: s[i] else: '\0'

  let idx = find(tag, ver)
  if idx >= 0:
    # we found the version as a substring inside the `tag`. But we
    # need to watch out the the boundaries are not part of a
    # larger/different version number:
    result = safeCharAt(tag, idx-1) notin VersionChars and
      safeCharAt(tag, idx+ver.len) notin VersionChars

proc extractVersion*(s: string): string =
  var i = 0
  while i < s.len and s[i] notin {'0'..'9'}: inc i
  result = s.substr(i)

proc exec*(gitCmd: Command;
           path: Path;
           args: openArray[string],
           errorReportLevel: MsgKind = Error,
           subs: openArray[string] = [],
           requireRepo: bool = true,
           streamOutput: bool = false,
           ): (string, ResultCode) =
  var repl: seq[string] = @["DIR", quoteShell($path)]
  for s in subs:
    repl.add s
  let cmd = $gitCmd % repl
  if requireRepo and not isGitDir(path):
    result = ("Not a git repo", ResultCode(1))
  elif streamOutput:
    var cmdLine = cmd
    for i in 0..<args.len:
      cmdLine.add ' '
      if args[i].len > 0:
        cmdLine.add quoteShell(args[i])
    result = ("", ResultCode(execShellCmd(cmdLine)))
  else:
    result = silentExec(cmd, args)
  if result[1] != RES_OK:
    message errorReportLevel, "gitops", "Running Git failed:", $(int(result[1])), "command:", "`$1 $2`" % [cmd, join(args, " ")]

proc gitMetadataDir(path: Path): Path =
  if path.string.len == 0:
    return Path""
  let dotGit = path / Path".git"
  if dirExists($dotGit):
    return dotGit
  if fileExists($dotGit):
    for line in readFile($dotGit).splitLines():
      let entry = line.strip()
      if entry.startsWith("gitdir:"):
        let gitDir = entry.substr("gitdir:".len).strip()
        if gitDir.len == 0:
          return Path""
        return if isAbsolute(gitDir): Path(gitDir) else: path / Path(gitDir)
  Path""

proc commonGitDir(gitDir: Path): Path =
  if gitDir.string == "":
    return Path""
  let commonDirFile = gitDir / Path"commondir"
  if fileExists($commonDirFile):
    let common = readFile($commonDirFile).strip()
    if common.len > 0:
      return if isAbsolute(common): Path(common) else: gitDir / Path(common)
  gitDir

proc parseRemoteSection(line: string): string =
  let line = line.strip()
  const prefix = "[remote \""
  if line.startsWith(prefix) and line.endsWith("\"]"):
    result = line[prefix.len ..< line.len - 2]

proc configRemotes(path: Path): seq[string] =
  let gitDir = gitMetadataDir(path)
  if gitDir.string == "":
    return
  let configPath = commonGitDir(gitDir) / Path"config"
  if not fileExists($configPath):
    return
  for line in readFile($configPath).splitLines():
    let remote = parseRemoteSection(line)
    if remote.len > 0:
      result.add remote

proc configRemoteUrl(path: Path; remote: string): string =
  let gitDir = gitMetadataDir(path)
  if gitDir.string == "":
    return
  let configPath = commonGitDir(gitDir) / Path"config"
  if not fileExists($configPath):
    return

  var inRemoteSection = false
  for rawLine in readFile($configPath).splitLines():
    let line = rawLine.strip()
    if line.startsWith("["):
      inRemoteSection = parseRemoteSection(line) == remote
    elif inRemoteSection and line.startsWith("url"):
      let eq = line.find('=')
      if eq >= 0:
        return line[eq + 1 .. ^1].strip()

proc readPackedRef(gitDir, commonDir: Path; refName: string): string =
  for dir in [gitDir, commonDir]:
    if dir.string == "":
      continue
    let packedRefs = dir / Path"packed-refs"
    if not fileExists($packedRefs):
      continue
    for rawLine in readFile($packedRefs).splitLines():
      let line = rawLine.strip()
      if line.len == 0 or line[0] in {'#', '^'}:
        continue
      let parts = line.splitWhitespace()
      if parts.len >= 2 and parts[1] == refName:
        return parts[0]

proc readGitRef(path: Path; refName: string): string =
  let gitDir = gitMetadataDir(path)
  if gitDir.string == "":
    return
  let commonDir = commonGitDir(gitDir)

  for dir in [gitDir, commonDir]:
    if dir.string == "":
      continue
    let refPath = dir / Path(refName)
    if fileExists($refPath):
      let refContent = readFile($refPath).strip()
      if refContent.startsWith("ref:"):
        return readGitRef(path, refContent.substr("ref:".len).strip())
      return refContent

  readPackedRef(gitDir, commonDir, refName)

proc readGitHeadCommit(path: Path): string =
  let gitDir = gitMetadataDir(path)
  if gitDir.string == "":
    return
  let headPath = gitDir / Path"HEAD"
  if not fileExists($headPath):
    return
  let head = readFile($headPath).strip()
  if head.startsWith("ref:"):
    readGitRef(path, head.substr("ref:".len).strip())
  else:
    head

proc parseCommitRef(commit: string; origin = FromGitTag): VersionTag =
  if commit.len > 0:
    result = VersionTag(v: Version"", c: initCommitHash(commit.strip(), origin))

proc checkGitDiffStatus*(path: Path): string =
  let (outp, status) = exec(GitDiff, path, [])
  if outp.len != 0:
    "'git diff' not empty"
  elif status != RES_OK:
    "'git diff' returned non-zero"
  else:
    ""

proc listRemotes(path: Path): seq[string] =
  result = configRemotes(path)
  if result.len > 0:
    return
  let (outp, status) = exec(GitRemotesShow, path, [], Debug)
  if status == RES_OK:
    result = outp.splitLines().mapIt(it.strip()).filterIt(it.len > 0)
  else:
    result = @[]

proc remoteNameFromGitUrl*(rawUrl: string): string =
  if rawUrl.len == 0:
    return ""

  var u: Uri
  try:
    if rawUrl.startsWith("git@"):
      u = parseUri("ssh://" & rawUrl.replace(":", "/"))
    else:
      u = parseUri(rawUrl)
  except CatchableError:
    return ""

  if u.hostname.len == 0:
    return ""

  var p = u.path
  p.removePrefix("/")
  p.removeSuffix("/")
  p.removeSuffix(".git")
  let parts = p.split("/")
  if parts.len < 2:
    return ""

  let user = parts[^2]
  let repo = parts[^1]
  if user.len == 0:
    repo
  else:
    const invalidChars = (invalidFilenameChars + {'~'}).toSeq().mapIt(($it, ""))
    let sanitizedUser = user.multiReplace(invalidChars)
    repo & "." & sanitizedUser & "." & u.hostname

proc getRemoteUrlFor(path: Path; remote: string): string =
  result = configRemoteUrl(path, remote)
  if result.len > 0:
    return
  let (outp, status) = exec(
    GitRemoteUrl,
    path,
    ["remote." & remote & ".url"],
    Debug
  )
  if status != RES_OK:
    return ""
  result = outp.strip()

proc getCanonicalUrl*(path: Path; origin = "origin"): string =
  ## Returns the canonical URL stored in the `origin` remote.
  getRemoteUrlFor(path, origin)

proc ensureRemoteUrl(path: Path; remote, url: string; errorReportLevel: MsgKind = Warning): bool =
  if remote.len == 0 or url.len == 0 or not isGitDir(path):
    return false

  if getRemoteUrlFor(path, remote) == url:
    return true

  let remotes = listRemotes(path)
  if remote notin remotes:
    let (_, status) = exec(GitRemoteAdd, path, [remote, url], Debug)
    if status == RES_OK:
      return true
    message(errorReportLevel, path, "could not add remote '" & remote & "'")
    return false

  let (_, status) = exec(GitRemoteSetUrl, path, [remote, url], Debug)
  if status == RES_OK:
    return true
  message(errorReportLevel, path, "could not set URL for remote '" & remote & "'")
  false

proc ensureCanonicalOrigin*(path: Path; url: Uri; origin = "origin"; errorReportLevel: MsgKind = Warning): bool =
  ## Ensures `origin` exists and points to the canonical URL.
  ensureRemoteUrl(path, origin, $url, errorReportLevel)

proc ensureRemoteForUrl*(path: Path; url: Uri; errorReportLevel: MsgKind = Warning): string =
  ## Ensures a named remote exists for `url` (derived from `repo.user.host`).
  result = remoteNameFromGitUrl($url)
  if result.len == 0:
    return ""
  let fetchUrl =
    if $context().proxy != "":
      maybeUrlProxy(url)
    else:
      url
  discard ensureRemoteUrl(path, result, $fetchUrl, errorReportLevel)

proc atlasTagRefs(remote: string): string =
  "refs/atlas/tags/" & remote

proc atlasHeadRefs(remote: string): string =
  "refs/atlas/heads/" & remote

proc tagMirrorKey(remote: string): string =
  "remote." & remote & ".atlasTagMirror"

proc tagMirrorConfigArgs(remote: string): seq[string] =
  @["--local", tagMirrorKey(remote), "true"]

proc tagRefspec(remote: string): string =
  "+refs/tags/*:" & atlasTagRefs(remote) & "/*"

proc branchFetchArgs(remote: string): seq[string] =
  result = @["--no-prune", "--no-tags", "--no-prune-tags", "--refmap="]
  if ShallowClones in context().flags:
    result.add "--depth=1"
  result.add [remote, "+refs/heads/*:refs/remotes/" & remote & "/*"]

proc mirrorFetchArgs(remote: string; includeHeads, progress: bool): seq[string] =
  result = @["--atomic", "--prune", "--no-tags", "--no-prune-tags", "--refmap="]
  if progress:
    result.add "--progress"
  if ShallowClones in context().flags:
    result.add "--depth=1"
  result.add [remote, tagRefspec(remote)]
  if includeHeads:
    # Git applies --prune to every refspec. Stage heads alongside tags, then
    # copy them locally without pruning the user's remote-tracking branches.
    result.add "+refs/heads/*:" & atlasHeadRefs(remote) & "/*"

proc localUploadPack(source: string): string =
  # Only the local "fetch ." subprocess needs to see this ref namespace.
  # Git runs --upload-pack through its shell, including on Windows.
  let setting = quoteShellPosix("uploadpack.hideRefs=!" & source)
  "--upload-pack=git -c " & setting & " upload-pack"

proc tagSyncArgs(srcRemote, dstRemote: string): seq[string] =
  let source = atlasTagRefs(srcRemote)
  let refspec = "+" & source & "/*:" & atlasTagRefs(dstRemote) & "/*"
  @["--atomic", "--prune", "--no-tags", "--no-prune-tags", "--refmap=",
    localUploadPack(source), ".", refspec]

proc branchSyncArgs(source, dstRemote: string): seq[string] =
  let refspec = "+" & source & "/*:refs/remotes/" & dstRemote & "/*"
  @["--no-prune", "--no-tags", "--no-prune-tags", "--refmap=",
    localUploadPack(source), ".", refspec, "^" & source & "/HEAD"]

proc mirrorFetchCommands*(remote: string; includeHeads: bool; progress = true): seq[seq[string]] =
  result.add @["fetch"] & mirrorFetchArgs(remote, includeHeads, progress)
  result.add @["config"] & tagMirrorConfigArgs(remote)
  if includeHeads:
    result.add @["fetch"] & branchSyncArgs(atlasHeadRefs(remote), remote)

proc remoteUpdates(path: Path; canonicalRemote, origin: string): seq[RemoteUpdate] =
  var remotes = listRemotes(path)
  let index = remotes.find(canonicalRemote)
  if canonicalRemote.len > 0 and index != 0:
    if index > 0:
      remotes.delete(index)
    remotes.insert(canonicalRemote, 0)

  var remoteByUrl: Table[string, string]
  for name in remotes:
    let url = getRemoteUrlFor(path, name)
    let aliasOf =
      if name == origin and canonicalRemote.len > 0 and name != canonicalRemote: canonicalRemote
      elif url.len > 0: remoteByUrl.getOrDefault(url)
      else: ""
    result.add RemoteUpdate(name: name, aliasOf: aliasOf)
    if url.len > 0 and aliasOf.len == 0:
      remoteByUrl[url] = name

proc repoUpdateCommands*(path: Path; remote: string): seq[seq[string]] =
  ## Git commands that run in order for one repository during a parallel update.
  for update in remoteUpdates(path, remote, "origin"):
    if update.aliasOf.len > 0:
      result.add @["fetch"] & tagSyncArgs(update.aliasOf, update.name)
      result.add @["config"] & tagMirrorConfigArgs(update.name)
      result.add @["fetch"] & branchSyncArgs("refs/remotes/" & update.aliasOf, update.name)
    else:
      result.add mirrorFetchCommands(update.name, includeHeads = true)

proc fetchRemoteHeadsByName(path: Path; remote: string; errorReportLevel: MsgKind = Warning): bool =
  ## Fetch heads into refs/remotes/<remote>/ so branch names can be resolved.
  if remote.len == 0:
    return false
  let (outp, status) = exec(GitFetchHeads, path, branchFetchArgs(remote), errorReportLevel)
  if status != RES_OK:
    message(errorReportLevel, path, "could not fetch remote heads:", outp)
  status == RES_OK

proc headFetchKey(path: Path; remote: string): (string, string) =
  # A string key works with Nim 2.0, where Path has no hash overload.
  let directory = normalizedPath($path.absolutePath)
  when defined(windows):
    (directory.toLowerAscii(), remote)
  else:
    (directory, remote)

proc markRemoteHeadsFetched*(path: Path; remote: string) =
  if UpdateBeforeInstall in context().flags:
    context().remoteHeadFetches[headFetchKey(path, remote)] = hfFinished

proc fetchRemoteHeadsOnDemand(path: Path; remote: string; errorReportLevel: MsgKind): bool =
  # A successful fetch covers every branch. After a failure allow one later
  # lookup to retry, without repeating timeouts for every historical release.
  let key = headFetchKey(path, remote)
  let state = context().remoteHeadFetches.getOrDefault(key)
  if state == hfFinished:
    return false
  result = fetchRemoteHeadsByName(path, remote, errorReportLevel)
  context().remoteHeadFetches[key] =
    if result or state == hfRetry: hfFinished else: hfRetry

proc fetchRemoteMirror(path: Path; remote: string; includeHeads: bool;
                       errorReportLevel: MsgKind = Warning): bool =
  if remote.len == 0:
    return false
  for command in mirrorFetchCommands(remote, includeHeads, progress = false):
    let (outp, status) = exec(GitExe, path, @["-C", $path] & command, errorReportLevel)
    if status != RES_OK:
      message(errorReportLevel, path, "could not update remote refs:", outp)
      return false
  if includeHeads:
    markRemoteHeadsFetched(path, remote)
  true

proc fetchRemoteHeads*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): bool =
  let remote = resolveRemoteName(path, origin, errorReportLevel)
  if remote.len == 0:
    return false
  fetchRemoteHeadsByName(path, remote, errorReportLevel)

proc resolveRemoteName*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): string =
  ## Resolves the operational remote name from the canonical URL stored in `origin`.
  ## Ensures that remote exists (adding it from `origin` if needed).
  let canonicalUrl = getCanonicalUrl(path, origin)
  if canonicalUrl.len == 0:
    message(errorReportLevel, path, "missing canonical remote '" & origin & "'")
    return ""

  result = remoteNameFromGitUrl(canonicalUrl)
  if result.len == 0:
    message(errorReportLevel, path, "could not derive remote name from canonical URL: " & canonicalUrl)
    return ""

  let remotes = listRemotes(path)
  if result notin remotes:
    if not ensureRemoteUrl(path, result, canonicalUrl, errorReportLevel):
      return ""

    let originRefs = "refs/remotes/" & origin & "/"
    let (headRef, status) = execQuiet(GitSymbolicRef, path, [originRefs & "HEAD"])
    let originHead = headRef.strip()
    if status == RES_OK and originHead.startsWith(originRefs):
      let atlasRefs = "refs/remotes/" & result & "/"
      discard execQuiet(GitSymbolicRef, path,
        [atlasRefs & "HEAD", atlasRefs & originHead.substr(originRefs.len)])

  if $context().proxy != "":
    try:
      discard ensureRemoteUrl(path, result, $maybeUrlProxy(canonicalUrl.parseUri()), errorReportLevel)
    except CatchableError:
      discard

proc maybeUrlProxy*(url: Uri): Uri =
  result = url
  if $context().proxy != "":
    result = context().proxy
    result.path = url.path
    result.query = url.query
    result.anchor = url.anchor

  if url.scheme == "git":
    if ForceGitToHttps in context().flags:
      result.scheme = "https"
    else:
      result.scheme = ""

  if result.hostname == "github.com":
    result.path = result.path.strip(leading=false, trailing=true, {'/'})

proc cloneArgs*(url: Uri; dest: Path; shallow = false; mirrorTags = false;
                progress = false): seq[string] =
  let remote = remoteNameFromGitUrl($url)
  let useDepth = shallow or (ShallowClones in context().flags and
    ($context().proxy == "" or DumbProxy notin context().flags))
  # A single-branch shallow clone ignores additional fetch refspecs.
  # For full clones, request the tag mirror only for this invocation of Git.
  if mirrorTags and not useDepth and remote.len > 0:
    result = @["-c", "remote." & remote & ".fetch=" & tagRefspec(remote),
               "clone", "--config", tagMirrorKey(remote) & "=true"]
  else:
    result = @["clone"]
  if useDepth:
    result.add "--depth=1"
  if remote.len > 0:
    result.add ["--origin", remote]
  result.add "--no-tags"
  if progress:
    result.add "--progress"
  result.add [$maybeUrlProxy(url), $dest]

proc clone*(url: Uri, dest: Path; retries = 5; shallow = false;
            mirrorTags = false): (CloneStatus, string) =
  ## Submodules are initialized later, when the chosen commit is checked out.
  if dest.string.len == 0:
    return (OtherError, "empty clone destination")
  let args = cloneArgs(url, dest, shallow, mirrorTags)
  let (_, status) = exec(GitExe, dest, args, Debug, requireRepo = false, streamOutput = true)
  if status == RES_OK:
    discard ensureCanonicalOrigin(dest, url)
    return (Ok, "")

  const Pauses = [0, 1000, 2000, 3000, 4000, 6000]
  for i in 1..retries:
    os.sleep(Pauses[min(i, Pauses.len()-1)])
    let (outp, status) = exec(GitExe, dest, args, Debug, requireRepo = false)
    if status == RES_OK:
      discard ensureCanonicalOrigin(dest, url)
      return (Ok, "")
    elif "not found" in outp or "Not a git repo" in outp:
      return (NotFound, "not found")
    else:
      result[1] = outp

  result[0] = NotFound

proc gitDescribeRefTag*(path: Path, commit: string): string =
  let (lt, status) = exec(GitDescribe, path, ["--tags", commit])
  result = if status == RES_OK: strutils.strip(lt) else: ""

proc commitDistance*(path: Path; base, target: CommitHash): int =
  ## Returns the number of commits after `base` leading to `target`.
  ## Returns -1 when the commits are missing or `base` is not an ancestor.
  if base.isEmpty() or target.isEmpty():
    return -1

  let (_, ancestorStatus) = exec(
    GitMergeBase, path, ["--is-ancestor", base.h, target.h], Debug)
  if ancestorStatus != RES_OK:
    return -1

  let (count, countStatus) = exec(
    GitRevList, path, ["--count", base.h & ".." & target.h], Debug)
  if countStatus == RES_OK:
    try:
      result = parseInt(count.strip())
    except ValueError:
      result = -1
  else:
    result = -1

proc tipFromRef(path: Path; remoteName, remoteRef: string; errorReportLevel: MsgKind; isLocalOnly: bool): VersionTag =
  let commit =
    if isLocalOnly or remoteRef.len == 0:
      readGitHeadCommit(path)
    else:
      readGitRef(path, "refs/remotes/" & remoteRef)
  if commit.len > 0:
    result = parseCommitRef(commit, FromHead)
    result.isTip = true
    return

  let cmd =
    if isLocalOnly or remoteRef.len == 0:
      GitLogLocal
    else:
      GitLog
  if not isLocalOnly and remoteRef.len == 0:
    message(errorReportLevel, path, "could not find remote head for '" & remoteName & "'; using local HEAD at:", $path)
  var args: seq[string] = @["-n1"]
  if cmd == GitLog:
    args.add remoteRef
  let (outp1, status1) = exec(cmd, path, args, Warning)
  var allVersions: seq[VersionTag]
  if status1 == RES_OK:
    allVersions = parseTaggedVersions(outp1, requireVersions = false)
    if allVersions.len > 0:
      result = allVersions[0]
      result.isTip = true

proc loadRepoMetadata*(
    path: Path;
    origin = "origin";
    expectedCanonicalUrl = "";
    errorReportLevel: MsgKind = Warning;
    isLocalOnly = false
): RepoMetadata =
  result = RepoMetadata(path: path, origin: origin, isLocalOnly: isLocalOnly)
  result.currentCommit = currentGitCommit(path, errorReportLevel)

  if not isLocalOnly:
    if expectedCanonicalUrl.len > 0:
      discard ensureRemoteUrl(path, origin, expectedCanonicalUrl, errorReportLevel)
    result.canonicalUrl = getCanonicalUrl(path, origin)
    result.remoteName = resolveRemoteName(path, origin, errorReportLevel)
    result.remoteRef = resolveRemoteTipRef(path, result.remoteName)
    if result.remoteName.len > 0 and result.remoteRef.len == 0:
      # Ensure we have remote heads available for branch resolution.
      if fetchRemoteHeadsOnDemand(path, result.remoteName, errorReportLevel):
        result.remoteRef = resolveRemoteTipRef(path, result.remoteName)

  result.originTip = tipFromRef(path, result.remoteName, result.remoteRef, errorReportLevel, isLocalOnly)

proc findOriginTip*(repo: RepoMetadata; errorReportLevel: MsgKind = Warning): VersionTag =
  if repo.originTip.commit.isEmpty():
    tipFromRef(repo.path, repo.remoteName, repo.remoteRef, errorReportLevel, repo.isLocalOnly)
  else:
    repo.originTip

proc findOriginTip*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning, isLocalOnly = false): VersionTag =
  let repo = loadRepoMetadata(path, origin, errorReportLevel = errorReportLevel, isLocalOnly = isLocalOnly)
  findOriginTip(repo, errorReportLevel)

proc hasTagMirror*(repo: RepoMetadata): bool =
  if repo.remoteName.len == 0:
    return false
  let (value, status) = execQuiet(GitConfig, repo.path,
    ["--local", "--get", tagMirrorKey(repo.remoteName)])
  status == RES_OK and value.strip() == "true"

proc releaseTagRefs(repo: RepoMetadata): seq[string] =
  if repo.hasTagMirror():
    return @[atlasTagRefs(repo.remoteName)]

  # Older checkouts may only have local or legacy remote-tracking tags.
  result = @["refs/tags"]
  if repo.remoteName.len > 0:
    result.add "refs/remotes/" & repo.remoteName & "/tags"

proc tagRefsSnapshot*(repo: RepoMetadata; errorReportLevel: MsgKind = Debug): string =
  ## Returns the tag refs used for release discovery, including their targets.
  ##
  ## Unlike the branch tip, this changes when a tag is added to an existing
  ## commit, so release caches can use it to detect newly published versions.
  if not isGitDir(repo.path):
    return

  let refs = @["--format=%(refname) %(objectname)"] & releaseTagRefs(repo)
  let (outp, status) = exec(GitForEachRef, repo.path, refs, errorReportLevel)
  if status == RES_OK:
    result = outp.strip()

proc collectTaggedVersions*(repo: RepoMetadata; errorReportLevel: MsgKind = Debug): seq[VersionTag] =
  let tip = findOriginTip(repo, errorReportLevel)

  const format = "--format=%(if)%(*objectname)%(then)%(*objectname)%(else)" &
    "%(objectname)%(end) %(refname)"
  let refs = @[format] & releaseTagRefs(repo)
  let (outp, status) = exec(GitForEachRef, repo.path, refs, errorReportLevel)
  if status == RES_OK:
    result = parseTaggedVersions(outp)
    if result.len > 0 and tip.isTip:
      if result[0].c == tip.c:
        result[0].isTip = true
  else:
    message(errorReportLevel, repo.path, "could not collect tagged commits at:", $repo.path)

proc collectTaggedVersions*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Debug, isLocalOnly = false): seq[VersionTag] =
  let repo = loadRepoMetadata(path, origin, errorReportLevel = errorReportLevel, isLocalOnly = isLocalOnly)
  collectTaggedVersions(repo, errorReportLevel)

proc collectFileCommits*(repo: RepoMetadata; file: Path; errorReportLevel: MsgKind = Warning): seq[VersionTag] =
  let tip = findOriginTip(repo, errorReportLevel)

  if not repo.isLocalOnly and repo.remoteName.len == 0:
    return @[]
  let cmd =
    if repo.isLocalOnly or repo.remoteRef.len == 0:
      GitLogLocal
    else:
      GitLog
  var args: seq[string] = @[]
  if cmd == GitLog:
    args.add repo.remoteRef
  args.add "--"
  args.add $file
  let (outp, status) = exec(cmd, repo.path, args, Warning)
  if status == RES_OK:
    result = parseTaggedVersions(outp, requireVersions = false)
    if result.len > 0 and tip.isTip:
      if result[0].c == tip.c:
        result[0].isTip = true
  else:
    message(errorReportLevel, file, "could not collect file commits at:", $file)

proc collectFileCommits*(path, file: Path; origin = "origin"; errorReportLevel: MsgKind = Warning, isLocalOnly = false): seq[VersionTag] =
  let repo = loadRepoMetadata(path, origin, errorReportLevel = errorReportLevel, isLocalOnly = isLocalOnly)
  collectFileCommits(repo, file, errorReportLevel)

proc versionToCommit*(path: Path; origin = "origin"; algo: ResolutionAlgorithm; query: VersionInterval): CommitHash =
  let allVersions = collectTaggedVersions(path, origin)
  case algo
  of MinVer:
    result = selectBestCommitMinVer(allVersions, query)
  of SemVer:
    result = selectBestCommitSemVer(allVersions, query)
  of MaxVer:
    result = selectBestCommitMaxVer(allVersions, query)

proc shortToCommit*(path: Path, short: CommitHash): CommitHash =
  let (cc, status) = exec(GitRevParse, path, [short.h])
  info path, "shortToCommit: ", $short, "result:", cc
  result = initCommitHash("", FromHead)
  if status == RES_OK:
    let vtags = parseTaggedVersions(cc, requireVersions = false)
    if vtags.len() == 1:
      result = vtags[0].c

proc countMatchingObjects(path: Path; prefix: string): int =
  let (output, status) = execQuiet(GitRevParse, path, ["--disambiguate=" & prefix])
  if status == RES_OK:
    for line in output.splitLines():
      if line.startsWith(prefix) and line.isLowerAlphaNum():
        inc result

proc expandSpecial*(repo: var RepoMetadata; vtag: VersionTag; resolved: var ResolvedRef;
                    errorReportLevel: MsgKind = Warning): VersionTag =
  resolved = ResolvedRef()
  if vtag.version.isHead():
    return findOriginTip(repo, errorReportLevel)

  let query = vtag.version.string.substr(1)
  let isFullCommit = initCommitHash(query, FromNimbleFile).isFull()
  let shortHex = vtag.version.isCommit and query.len < 40

  template processSpecial(cc: string; refKind: RefKind) =
    let vtags = parseTaggedVersions(cc, requireVersions = false)
    if vtags.len() == 1:
      result.c = vtags[0].c
      resolved = ResolvedRef(kind: refKind, target: result.c.h)
      if refKind == refCommit:
        result.v = Version("#" & $(result.c))
        result.isPinned = true
      elif shortHex and countMatchingObjects(repo.path, query) > 0:
        warn repo.path, "ambiguous Git ref", $vtag.version,
          "using named ref at", result.c.h, "use a full hash to pin a commit"
    info repo.path, "expandSpecial: ", $vtag, "result:", repr result

  result = VersionTag(v: vtag.version, c: initCommitHash("", FromHead))
  if not isFullCommit:
    var cc = readGitRef(repo.path, "refs/heads/" & query)
    if cc.len == 0 and repo.remoteName.len > 0:
      cc = readGitRef(repo.path, "refs/remotes/" & repo.remoteName & "/" & query)
    if cc.len > 0:
      processSpecial(cc, refBranch)
      return

  let useTagMirror = not isFullCommit and repo.hasTagMirror()
  let tagName = if query.startsWith("refs/tags/"): query.substr("refs/tags/".len) else: query
  if useTagMirror or (not isFullCommit and readGitRef(repo.path, "refs/tags/" & tagName).len > 0):
    let tagBase = if useTagMirror: atlasTagRefs(repo.remoteName) else: "refs/tags"
    let tagRef = tagBase & "/" & tagName & "^{commit}"
    let (cc, status) = execQuiet(GitRevParse, repo.path, ["--verify", "--end-of-options", tagRef])
    if status == RES_OK:
      processSpecial(cc, refTag)
      return

  # A bare rev-parse echoes a full hash even when its object is absent.
  let verifyArgs = ["--verify", "--end-of-options", query & "^{commit}"]
  var (commit, status) = execQuiet(GitRevParse, repo.path, verifyArgs)
  var kind = if isFullCommit or shortHex: refCommit else: refBranch
  if status != RES_OK and shortHex and countMatchingObjects(repo.path, query) > 1:
    resolved.kind = refAmbiguous
    warn repo.path, "ambiguous commit abbreviation", $vtag.version, "use a longer hash"
    return
  if status == RES_OK and useTagMirror:
    let (refName, _) = execQuiet(GitRevParse, repo.path,
      ["--symbolic-full-name", "--verify", "--end-of-options", query])
    if refName.startsWith("refs/tags/"):
      status = ResultCode(1)

  if status != RES_OK and repo.remoteName.len > 0:
    if isFullCommit:
      # A commit may be advertised outside the heads and tags we normally fetch.
      var fetchArgs = @["--no-tags"]
      if ShallowClones in context().flags:
        fetchArgs.add "--depth=1"
      fetchArgs.add [repo.remoteName, query]
      let (_, fetchStatus) = execQuiet(GitFetch, repo.path, fetchArgs)
      if fetchStatus == RES_OK:
        (commit, status) = execQuiet(GitRevParse, repo.path, verifyArgs)
    else:
      kind = refBranch
      let remoteArgs = ["--verify", "--end-of-options", repo.remoteName & "/" & query & "^{commit}"]
      (commit, status) = execQuiet(GitRevParse, repo.path, remoteArgs)
      if status != RES_OK and fetchRemoteHeadsOnDemand(repo.path, repo.remoteName, Debug):
        repo.remoteRef = resolveRemoteTipRef(repo.path, repo.remoteName)
        repo.originTip = tipFromRef(
          repo.path, repo.remoteName, repo.remoteRef, errorReportLevel, repo.isLocalOnly)
        (commit, status) = execQuiet(GitRevParse, repo.path, remoteArgs)
  if status == RES_OK:
    processSpecial(commit, kind)
  else:
    message(errorReportLevel, repo.path, "could not resolve special version to a commit:", $vtag.version)

proc expandSpecial*(repo: var RepoMetadata; vtag: VersionTag;
                    errorReportLevel: MsgKind = Warning): VersionTag =
  var resolved: ResolvedRef
  result = expandSpecial(repo, vtag, resolved, errorReportLevel)

proc expandSpecial*(path: Path; origin = "origin"; vtag: VersionTag, errorReportLevel: MsgKind = Warning): VersionTag =
  var repo = loadRepoMetadata(path, origin, errorReportLevel = errorReportLevel)
  expandSpecial(repo, vtag, errorReportLevel)

proc listFiles*(path: Path): seq[string] =
  let (outp, status) = exec(GitLsFiles, path, [])
  if status == RES_OK:
    result = outp.splitLines().mapIt(it.strip())
  else:
    result = @[]

proc showFile*(path: Path, commit: CommitHash, file: string): string =
  let (outp, status) = exec(GitShowFiles, path, [commit.h & ":" & $file])
  if status == RES_OK:
    result = outp
  else:
    result = ""

proc listFiles*(path: Path, commit: CommitHash): seq[string] =
  let (outp, status) = exec(GitListFiles, path, [commit.h])
  if status == RES_OK:
    result = outp.splitLines().mapIt(it.strip())
  else:
    result = @[]

proc listRemoteTags*(path: Path, url: string, errorReportLevel: MsgKind = Debug): (seq[VersionTag], bool) =
  var url = maybeUrlProxy(url.parseUri())

  let (outp, status) = exec(GitLsRemote, path, [$url], errorReportLevel)
  if status == RES_OK:
    result = (parseTaggedVersions(outp), true)
  else:
    result = (@[], false)

proc currentGitCommit*(path: Path, errorReportLevel: MsgKind = Info): CommitHash =
  let headCommit = readGitHeadCommit(path)
  if headCommit.len > 0:
    return initCommitHash(headCommit, FromGitTag)
  let (currentCommit, status) = exec(GitCurrentCommit, path, [], errorReportLevel)
  if status == RES_OK:
    return initCommitHash(currentCommit.strip(), FromGitTag)
  else:
    return initCommitHash("", FromNone)

proc checkoutGitCommitKnown(path: Path; commit, currentCommit: CommitHash; currentIsKnown: bool; errorReportLevel: MsgKind): bool =
  if currentCommit.isFull() and currentCommit == commit:
    return true

  if not currentIsKnown:
    let currentCommit = currentGitCommit(path)
    if currentCommit.isFull() and currentCommit == commit:
      return true

  let (_, statusB) = exec(GitCheckout, path, [commit.h], errorReportLevel)
  if statusB != RES_OK:
    message(errorReportLevel, path, "could not checkout commit " & $commit)
    result = false
  else:
    trace path, "updated package to ", $commit
    result = true

proc checkoutGitCommit*(path: Path, commit: CommitHash, errorReportLevel: MsgKind = Warning): bool =
  checkoutGitCommitKnown(path, commit, initCommitHash("", FromNone), false, errorReportLevel)

proc checkoutGitCommit*(path: Path, commit, currentCommit: CommitHash, errorReportLevel: MsgKind = Warning): bool =
  checkoutGitCommitKnown(path, commit, currentCommit, true, errorReportLevel)

proc checkoutGitCommitFull*(path: Path; commit: CommitHash; origin = "origin";
                            errorReportLevel: MsgKind = Warning): bool =
  var smExtraArgs: seq[string] = @[]
  result = true
  let currentCommit = currentGitCommit(path)
  let alreadyAtCommit = currentCommit.isFull() and currentCommit == commit

  if ShallowClones in context().flags and commit.isFull() and not alreadyAtCommit:
    smExtraArgs.add "--depth=1"

    let remote = resolveRemoteName(path, origin, errorReportLevel)
    if remote.len == 0:
      message(errorReportLevel, $path, "could not resolve remote from canonical '" & origin & "'")
      return false
    let extraArgs =
      if DumbProxy in context().flags: ""
      elif ShallowClones notin context().flags: "--update-shallow"
      else: ""
    let (_, status) = exec(GitFetch, path, [extraArgs, "--no-tags", remote, commit.h], errorReportLevel)
    if status != RES_OK:
      message(errorReportLevel, $path, "could not fetch commit " & $commit)
      result = false
    else:
      trace($path, "fetched package commit " & $commit)
  elif commit.isShort() and not alreadyAtCommit:
    info($path, "found short commit id; doing full fetch to resolve " & $commit)
    let (outp, status) = exec(GitFetch, path, ["--unshallow", "--no-tags"])
    if status != RES_OK:
      message(errorReportLevel, $path, "could not fetch: " & outp)
      result = false
    else:
      trace($path, "fetched package updates ")

  if not alreadyAtCommit:
    let (_, status) = exec(GitCheckout, path, [commit.h], errorReportLevel)
    if status != RES_OK:
      message(errorReportLevel, $path, "could not checkout commit " & $commit)
      result = false
    else:
      trace $path, "updated package to:", $commit

  if fileExists(path / Path".gitmodules"):
    notice relativeToWorkspace(path), "Found submodules; Updating..."
    let (_, subModStatus) = exec(GitSubModUpdate, path, smExtraArgs)
    if subModstatus != RES_OK:
      message(errorReportLevel, $path, "could not update submodules")
      result = false
    else:
      debug($path, "updated submodules")

proc gitPull*(path: Path; errorReportLevel = Error) =
  let (outp, status) = exec(GitPull, path, [], Debug)
  if status != RES_OK:
    debug path, "git pull error: \n" & outp.splitLines().mapIt("\n>>> " & it).join("")
    message(errorReportLevel, path, "could not 'git pull'")

proc gitTag*(path: Path, tag: string) =
  let (_, status) = exec(GitTag, path, [tag])
  if status != RES_OK:
    error(path, "could not 'git tag " & tag & "'")

proc pushTag*(path: Path; origin = "origin"; tag: string) =
  let remote = resolveRemoteName(path, origin)
  if remote.len == 0:
    error(path, "could not resolve remote from canonical '" & origin & "'")
    return
  let (outp, status) = exec(GitPush, path, [remote, tag])
  if status != RES_OK:
    error(path, "could not 'git push " & remote & " " & tag & "'")
  elif outp.strip() == "Everything up-to-date":
    info(path, "is up-to-date")
  else:
    info(path, "successfully pushed tag: " & tag)

proc incrementTag*(displayName, lastTag: string; field: Natural): string =
  var startPos =
    if lastTag[0] in {'0'..'9'}: 0
    else: 1
  var endPos = lastTag.find('.', startPos)
  if field >= 1:
    for i in 1 .. field:
      if endPos == -1:
        error displayName, "the last tag '" & lastTag & "' is missing . periods"
        return ""
      startPos = endPos + 1
      endPos = lastTag.find('.', startPos)
  if endPos == -1:
    endPos = len(lastTag)
  let patchNumber = parseInt(lastTag[startPos..<endPos])
  lastTag[0..<startPos] & $(patchNumber + 1) & lastTag[endPos..^1]

proc incrementLastTag*(path: Path, field: Natural): string =
  let (ltr, status) = exec(GitLastTaggedRef, path, [])
  if status != RES_OK or ltr == "":
    "v0.0.1" # assuming no tags have been made yet
  else:
    let
      lastTaggedRef = ltr.strip()
      lastTag = gitDescribeRefTag(path, lastTaggedRef)
      currentCommit = exec(GitCurrentCommit, path, [])[0].strip()

    if lastTaggedRef == "":
      "v0.0.1" # assuming no tags have been made yet
    elif lastTaggedRef == "" or lastTaggedRef == currentCommit:
      info path, "the current commit '" & currentCommit & "' is already tagged '" & lastTag & "'"
      lastTag
    else:
      incrementTag($path, lastTag, field)

# proc needsCommitLookup*(commit: string): bool {.inline.} =
#   '.' in commit or commit == InvalidCommit

proc isShortCommitHash*(commit: string): bool {.inline.} =
  commit.len >= 4 and commit.len < 40

proc getRemoteUrl*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): string =
  ## Returns the URL for the operational remote (derived from the canonical URL stored in `origin`).
  let remote = resolveRemoteName(path, origin, errorReportLevel)
  if remote.len == 0:
    return ""
  getRemoteUrlFor(path, remote)

proc hasNewTags*(path: Path; origin = "origin"): Option[tuple[outdated: bool, newTags: int]] =
  ## determine if the given git repo `f` is updateable
  ## returns an option tuple with the outdated flag and the number of new tags
  ## the option is none if the repo doesn't have remote url or remote tags

  info path, "checking is package is up to date..."

  # TODO: does --update-shallow fetch tags on a shallow repo?
  let localTags = collectTaggedVersions(path, origin).toHashSet()

  let url = getRemoteUrl(path, origin)
  if url.len == 0:
    return none(tuple[outdated: bool, newTags: int])
  let (remoteTagsList, lsStatus) = listRemoteTags(path, url)
  let remoteTags = remoteTagsList.toHashSet()

  if not lsStatus:
    warn path, "git list remote tags failed, skipping"
    return none(tuple[outdated: bool, newTags: int])

  let newTags = remoteTags - localTags
  if newTags.len > 0:
    warn path, "got new versions:", $newTags
    return some((true, newTags.len))
  elif remoteTags.len() == 0:
    info path, "no remote tags found"
    return none(tuple[outdated: bool, newTags: int])

  return some((false, 0))

proc remoteRefsSnapshot(path: Path; remote: string; onlyTags: bool): tuple[ok: bool, refs: string] =
  var refs = @["--format=%(objectname) %(refname)", atlasTagRefs(remote)]
  if not onlyTags:
    refs.add "refs/remotes/" & remote
  let (outp, status) = exec(
    GitForEachRef,
    path,
    refs,
    Debug
  )
  if status != RES_OK:
    return (false, "")
  (true, outp.strip())

proc countUpdatedRefs(beforeRefs, afterRefs: string): int =
  var beforeByRef = initTable[string, string]()

  for line in beforeRefs.splitLines():
    let parts = line.splitWhitespace()
    if parts.len >= 2:
      beforeByRef[parts[1]] = parts[0]

  for line in afterRefs.splitLines():
    let parts = line.splitWhitespace()
    if parts.len < 2:
      continue
    let refName = parts[1]
    let refCommit = parts[0]
    if refName notin beforeByRef or beforeByRef[refName] != refCommit:
      inc result
    beforeByRef.del(refName)
  result += beforeByRef.len

proc updateRemote*(path: Path; remote: string; onlyTags = false): bool =
  if remote.len == 0:
    warn path, "no remote found; cannot update"
    return false

  let beforeFetch = remoteRefsSnapshot(path, remote, onlyTags)

  if onlyTags:
    if not fetchRemoteTagsByName(path, remote):
      error(path, "could not update remote tags: " & remote)
      return false
    let afterFetch = remoteRefsSnapshot(path, remote, onlyTags)
    if beforeFetch.ok and afterFetch.ok:
      if beforeFetch.refs == afterFetch.refs:
        notice(path, "tags already up to date: " & remote)
      else:
        let updatedRefs = countUpdatedRefs(beforeFetch.refs, afterFetch.refs)
        let refLabel = if updatedRefs == 1: " ref" else: " refs"
        warn(path, "updated remote tags: " & remote & " (" &
          $updatedRefs & refLabel & " updated)")
    else:
      warn(path, "updated remote tags: " & remote)
    return true
  else:
    if not fetchRemoteMirror(path, remote, includeHeads = true):
      error(path, "could not update remote heads/tags: " & remote)
      return false
    let afterFetch = remoteRefsSnapshot(path, remote, onlyTags)
    if beforeFetch.ok and afterFetch.ok:
      if beforeFetch.refs == afterFetch.refs:
        notice(path, "up to date: " & remote)
      else:
        let updatedRefs = countUpdatedRefs(beforeFetch.refs, afterFetch.refs)
        let refLabel = if updatedRefs == 1: " ref" else: " refs"
        warn(path, "updated remote: " & remote & " (" &
          $updatedRefs & refLabel & " updated)")
    else:
      warn(path, "updated remote: " & remote)
    return true

proc syncRemoteRefs(path: Path; srcRemote, dstRemote: string; onlyTags: bool): bool =
  if srcRemote.len == 0 or dstRemote.len == 0:
    return false
  if srcRemote == dstRemote:
    return true

  let (_, tagStatus) = execQuiet(GitFetch, path, tagSyncArgs(srcRemote, dstRemote))
  if tagStatus != RES_OK:
    return false
  let (_, configStatus) = execQuiet(GitConfig, path, tagMirrorConfigArgs(dstRemote))
  if configStatus != RES_OK:
    return false
  if not onlyTags:
    let (_, branchStatus) = execQuiet(GitFetch, path, branchSyncArgs("refs/remotes/" & srcRemote, dstRemote))
    return branchStatus == RES_OK
  true

proc updateRepo*(path: Path; origin = "origin"; onlyTags = false) =
  ## updates all remotes for the repo
  if not isGitDir(path):
    info path, "not a git repo; cannot update"
    return

  # Keep canonical remote setup in sync before iterating all remotes.
  let canonicalUrl = getCanonicalUrl(path, origin)
  let canonicalRemote =
    if canonicalUrl.len > 0:
      resolveRemoteName(path, origin)
    else:
      ""

  let updates = remoteUpdates(path, canonicalRemote, origin)
  if updates.len == 0:
    info path, "no remotes found; cannot update"
    return

  var hasErrors = false
  var updated: HashSet[string]
  for update in updates:
    if update.aliasOf in updated:
      if syncRemoteRefs(path, update.aliasOf, update.name, onlyTags):
        updated.incl update.name
        continue
      warn path, "could not sync remote alias refs '" & update.aliasOf & "' -> '" & update.name & "'"

    if updateRemote(path, update.name, onlyTags):
      updated.incl update.name
    else:
      hasErrors = true

  if hasErrors:
    if onlyTags:
      error(path, "could not update repo tags across remotes")
    else:
      error(path, "could not update repo remotes")
  else:
    if onlyTags:
      info(path, "successfully updated repo tags")
    else:
      info(path, "successfully updated repo")

proc fetchRemoteTagsByName(path: Path; remote: string; errorReportLevel: MsgKind = Warning): bool =
  ## Fetch and prune this remote's Atlas tag mirror.
  fetchRemoteMirror(path, remote, includeHeads = false, errorReportLevel = errorReportLevel)

proc fetchRemoteTags*(path: Path; origin = "origin"; errorReportLevel: MsgKind = Warning): bool =
  let remote = resolveRemoteName(path, origin, errorReportLevel)
  if remote.len == 0:
    return false
  fetchRemoteTagsByName(path, remote, errorReportLevel)

proc fetchRemoteTags*(repo: RepoMetadata; errorReportLevel: MsgKind = Warning): bool =
  if repo.remoteName.len == 0:
    return false
  fetchRemoteTagsByName(repo.path, repo.remoteName, errorReportLevel)
