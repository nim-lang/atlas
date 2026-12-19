import std/[os, osproc, streams, strutils, tempfiles, unittest]

import basic/[nimblecontext, nimbleparser, pkgurls, reporters]
from basic/deptypes import HasBrokenDep

const RepoRoot = currentSourcePath().parentDir().parentDir()

proc run(command: string; workingDir = ""): tuple[output: string, exitCode: int] =
  execCmdEx(command, workingDir = workingDir,
            options = {poStdErrToStdOut, poUsePath})

proc runProgram(program: string; args: seq[string]; workingDir: string):
    tuple[output: string, exitCode: int] =
  let process = startProcess(program, workingDir = workingDir, args = args,
                             options = {poStdErrToStdOut})
  result.output = process.outputStream.readAll()
  result.exitCode = process.waitForExit()
  process.close()

proc initPackage(dir, name, version: string; requires: openArray[string] = []) =
  createDir(dir)
  var lines = @["version = \"" & version & "\""]
  for requirement in requires:
    lines.add("requires \"" & requirement & "\"")
  writeFile(dir / (name & ".nimble"), lines.join("\n") & "\n")
  writeFile(dir / (name & ".nim"), "discard\n")
  let commands = [
    "git init -b master",
    "git config user.name test-user",
    "git config user.email test@example.com",
    "git add .",
    "git commit -m release-" & version,
    "git tag v" & version
  ]
  for command in commands:
    let res = run(command, dir)
    doAssert res.exitCode == 0, command & "\n" & res.output

proc git(dir: string; args: varargs[string]): string {.discardable.} =
  let command = "git " & quoteShellCommand(args)
  let res = run(command, dir)
  doAssert res.exitCode == 0, command & "\n" & res.output
  res.output.strip()

proc buildAtlas(outputPath: string) =
  let command = "nim c -d:debug -o:" & outputPath.quoteShell() & " " &
    (RepoRoot / "src/atlas.nim").quoteShell()
  let res = run(command, RepoRoot)
  doAssert res.exitCode == 0, res.output

proc writeConfig(dir: string) =
  createDir(dir / "deps")
  createDir(dir / "deps/.cache")
  writeFile(dir / "deps/.cache/packages.json", "[]\n")
  writeFile(dir / "atlas.config", """
{
  "deps": "deps",
  "nameOverrides": {"$+": "file://./buildGraph/$#"},
  "urlOverrides": {},
  "plugins": "",
  "resolver": "SemVer",
  "graph": null
}
""")

proc createFailureWorkspace(dir: string) =
  createDir(dir)
  createDir(dir / "buildGraph")
  initPackage(dir / "buildGraph/shared", "shared", "1.0.0")
  initPackage(dir / "buildGraph/consumer_a", "consumer_a", "1.0.0",
              ["shared == 1.0.0"])
  initPackage(dir / "buildGraph/consumer_b", "consumer_b", "1.0.0",
              ["shared == 2.0.0"])
  writeFile(dir / "failure.nimble", """
version = "0.1.0"
requires "consumer_a"
requires "consumer_b"
""")
  writeConfig(dir)
  writeFile(dir / "nim.cfg", "sentinel configuration\n")

proc createSuccessWorkspace(dir: string) =
  createDir(dir)
  writeFile(dir / "success.nimble", "version = \"0.1.0\"\n")
  writeConfig(dir)

if paramCount() > 0 and paramStr(1) == "reporter-child":
  resetAtlasReporter()
  setAtlasNoColors(true)
  setAtlasVerbosity(Error)
  for index in 1 .. 7:
    error "source" & $index, "failure " & $index
  atlasWriteErrorSummary()
  stdout.writeLine "count=" & $atlasErrors()
  resetAtlasReporter()
  atlasWriteErrorSummary()
  stdout.writeLine "reset-count=" & $atlasErrors()
  quit 0

if paramCount() > 0 and paramStr(1) == "missing-packages-child":
  setAtlasNoColors(true)
  setAtlasVerbosity(Notice)
  var nc = NimbleContext()
  for file in ["faststreams-a", "faststreams-b", "serialization"]:
    let path = Path(file & ".nimble")
    let release = nc.parseNimbleFile(path)
    doAssert release.status == HasBrokenDep
    doAssert $path in release.err
  resetAtlasMessageHistory()
  stdout.writeLine "next command"
  setAtlasVerbosity(Debug)
  discard nc.parseNimbleFile(Path"faststreams-a.nimble")
  quit 0

if paramCount() > 0 and paramStr(1) == "repeated-messages-child":
  setAtlasNoColors(true)
  setAtlasVerbosity(Notice)
  for _ in 1..3:
    notice "atlas:expand", "expanding packages"
    warn "atlas:nimblecontext", "conflicting package URL:", "second URL"
  warn "atlas:nimblecontext", "conflicting package URL:", "third URL"
  resetAtlasReporter()
  notice "atlas:expand", "expanding packages"
  quit 0

suite "CLI failure summary":
  test "failed install preserves config and prints a final failure footer":
    let base = getTempDir() / "atlas_failure_summary"
    if dirExists(base):
      removeDir(base)
    createDir(base)
    defer:
      removeDir(base)

    let atlasBin = base / "atlas"
    buildAtlas(atlasBin)

    let failureDir = base / "failure"
    createFailureWorkspace(failureDir)
    let failed = runProgram(atlasBin,
      @["--colors:off", "--verbosity:normal", "install"], failureDir)

    check failed.exitCode != 0
    check readFile(failureDir / "nim.cfg") == "sentinel configuration\n"
    check "error summary:" in failed.output
    check "dependency conflict:" in failed.output
    check failed.output.count("expanding root package at:") == 1
    let failureSummary = failed.output.find("error summary:")
    check failureSummary >= 0
    check "dependency conflict:" in failed.output[failureSummary .. ^1]
    check failed.output.strip().splitLines()[^1].contains("(atlas) failed")
    check "Activating project deps" notin failed.output
    check "Running build steps" notin failed.output
    check "Wrote nim.cfg!" notin failed.output

    let successDir = base / "success"
    createSuccessWorkspace(successDir)
    let succeeded = runProgram(atlasBin,
      @["--colors:off", "--verbosity:error", "install"], successDir)
    check succeeded.exitCode == 0
    check "error summary:" notin succeeded.output
    let successLine = succeeded.output.strip().splitLines()[^1]
    check "[Success]" in successLine
    check "(atlas) completed successfully" in successLine

  test "reporter summary retains five errors without changing the count":
    let child = runProgram(getAppFilename(), @["reporter-child"], os.getCurrentDir())
    check child.exitCode == 0
    check "error summary: 7 errors reported; showing the last 5" in child.output
    let summary = child.output.find("error summary:")
    check summary >= 0
    let footer = child.output[summary .. ^1]
    check "failure 1" notin footer
    check "failure 2" notin footer
    for index in 3 .. 7:
      check "failure " & $index in footer
    check "count=7" in footer
    check footer.strip().endsWith("reset-count=0")

  test "install -U refreshes only on failure and retries once":
    let base = createTempDir("atlas-install-retry-", "")
    defer: removeDir(base)
    let atlasBin = base / ("atlas".addFileExt(ExeExt))
    buildAtlas(atlasBin)
    let workspace = base / "workspace"
    createSuccessWorkspace(workspace)
    let rootManifest = workspace / "success.nimble"
    let origin = base / "fixture"
    let depUrl = "https://example.invalid/owner/fixture"
    let dep = workspace / "deps" / "fixture"
    initPackage(origin, "fixture", "1.0.0")
    git(workspace, "clone", origin, dep)
    git(dep, "remote", "set-url", "origin", depUrl)
    let fixtureUrl = toWindowsFileUrl("file://" & origin)
    git(dep, "config", "url." & fixtureUrl & ".insteadOf", depUrl)

    # Keep package-index refreshes local as well.
    let registry = base / "registry"
    initPackage(registry, "registry", "1.0.0")
    writeFile(registry / "packages.json", "[]\n")
    git(registry, "add", "packages.json")
    git(registry, "-c", "commit.gpgSign=false", "commit", "-m", "Seed package index")
    git(workspace, "clone", registry, workspace / "deps" / ".packages")

    proc requireVersion(version: string) =
      writeFile(rootManifest, "version = \"0.1.0\"\nrequires \"" & depUrl & " == " & version & "\"\n")

    let options = @["--colors:off", "--verbosity:normal", "--noexec"]
    let retryNotice = "install failed; updating dependencies and retrying"
    let refreshNotice = "updating packages database"
    requireVersion("1.0.0")
    let warm = runProgram(atlasBin, options & @["install", "-U"], workspace)
    checkpoint warm.output
    require warm.exitCode == 0
    check refreshNotice notin warm.output
    check retryNotice notin warm.output

    writeFile(origin / "fixture.nimble", "version = \"2.0.0\"\n")
    git(origin, "add", "fixture.nimble")
    git(origin, "-c", "commit.gpgSign=false", "commit", "-m", "Update fixture")
    git(origin, "tag", "v2.0.0")
    requireVersion("2.0.0")
    let recovered = runProgram(atlasBin, options & @["-U", "install"], workspace)
    checkpoint recovered.output
    require recovered.exitCode == 0
    check recovered.output.count(retryNotice) == 1
    check recovered.output.count(refreshNotice) == 1
    check "[Error]" notin recovered.output
    check "error summary:" notin recovered.output
    check git(dep, "rev-parse", "HEAD") == git(origin, "rev-parse", "v2.0.0")

    writeFile(workspace / "deps" / ".cache" / "packages.json", "{")
    let repaired = runProgram(atlasBin, options & @["install", "-U"], workspace)
    checkpoint repaired.output
    require repaired.exitCode == 0
    check repaired.output.count(retryNotice) == 1
    check repaired.output.count(refreshNotice) == 1
    check "[Error]" notin repaired.output

    requireVersion("3.0.0")
    let cfg = readFile(workspace / "nim.cfg")
    let failed = runProgram(atlasBin, options & @["install", "--update-on-failure"], workspace)
    checkpoint failed.output
    check failed.exitCode != 0
    check failed.output.count(retryNotice) == 1
    check failed.output.count(refreshNotice) == 1
    check "error summary: 1 error reported" in failed.output
    check "dependency conflict:" in failed.output
    check readFile(workspace / "nim.cfg") == cfg

    requireVersion("2.0.0")
    let eager = runProgram(atlasBin, options & @["install", "-u", "-U"], workspace)
    checkpoint eager.output
    check eager.exitCode == 0
    check eager.output.count(refreshNotice) == 1
    check retryNotice notin eager.output

  test "identical notices and warnings print once per command":
    let child = runProgram(getAppFilename(), @["repeated-messages-child"], os.getCurrentDir())
    check child.exitCode == 0
    check child.output.count("expanding packages") == 2
    check child.output.count("conflicting package URL: second URL") == 1
    check child.output.count("conflicting package URL: third URL") == 1

  test "missing packages warn once per command across manifests and revisions":
    let dir = createTempDir("atlas-missing-packages-", "")
    defer: removeDir(dir)
    writeFile(dir / "faststreams-a.nimble", "requires \"std_shims\"\n")
    writeFile(dir / "faststreams-b.nimble", "requires \"STD_SHIMS\"\n")
    writeFile(dir / "serialization.nimble",
      "requires \"std_shims\"\nrequires \"another_missing\"\nrequires \"gh:invalid\"\n")
    let child = runProgram(getAppFilename(), @["missing-packages-child"], dir)
    checkpoint child.output
    check child.exitCode == 0
    let runs = child.output.split("next command")
    require runs.len == 2
    check runs[0].toLowerAscii().count("std_shims") == 1
    check runs[0].count("another_missing") == 1
    check "cannot resolve dependency package name: gh:invalid" in runs[0]
    check "name not found in packages database: std_shims" in runs[1]
    check "(faststreams-a.nimble) cannot resolve dependency package name: std_shims" in runs[1]
