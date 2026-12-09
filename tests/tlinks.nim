# Small program that runs the test cases

import std / [strutils, os, uri, jsonutils, json, tables, sequtils, tempfiles, unittest]
import std/terminal

import basic/[sattypes, context, reporters, pkgurls, compiledpatterns, versions]
import basic/[deptypes, nimblecontext, deptypesjson, nimbleparser, parse_requires]
import dependencies
import depgraphs
import integration_test_utils
import atlas, confighandler

ensureGitHttpServer()

proc setupGraph*(): seq[string] =
  let projs = @["proj_a", "proj_b", "proj_c", "proj_d"]
  if not dirExists("buildGraph"):
    createDir "buildGraph"
    withDir "buildGraph":
      for proj in projs:
        exec("git clone http://localhost:4242/buildGraph/$1" % [proj])
  for proj in projs:
    result.add(ospaths2.getCurrentDir() / "buildGraph" / proj)

proc setupGraphNoGitTags*(): seq[string] =
  let projs = @["proj_a", "proj_b", "proj_c", "proj_d"]
  if not dirExists("buildGraphNoGitTags"):
    createDir "buildGraphNoGitTags"
    withDir "buildGraphNoGitTags":
      for proj in projs:
        exec("git clone http://localhost:4242/buildGraphNoGitTags/$1" % [proj])
  for proj in projs:
    result.add(ospaths2.getCurrentDir() / "buildGraphNoGitTags" / proj)

suite "test link integration":
  setup:
    # setAtlasVerbosity(Trace)
    context().nameOverrides = Patterns()
    context().urlOverrides = Patterns()
    context().proxy = parseUri "http://localhost:4242"
    context().flags.incl DumbProxy
    context().depsDir = Path "deps"
    setAtlasErrorsColor(fgMagenta)

  test "setup and test target project":
      setAtlasVerbosity(Error)
      withDir "tests/ws_link_semver":
        removeDir("deps")
        project(paths.getCurrentDir())
        context().flags = {ListVersions}
        context().defaultAlgo = SemVer

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        check nc.lookup("proj_a").projectName == "proj_a"

        let dir = paths.getCurrentDir().absolutePath

        var graph = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=true)
        writeDepGraph(graph)

        checkpoint "\tgraph:\n" & $graph.toJson(ToJsonOptions(enumMode: joptEnumString))

        let form = graph.toFormular(SemVer)
        context().flags.incl DumpGraphs
        var sol: Solution
        solve(graph, form)
        writeActivationCache(graph)

        check graph.root.active
        check graph.pkgs[nc.createUrl("proj_a")].active
        check graph.pkgs[nc.createUrl("proj_b")].active
        check graph.pkgs[nc.createUrl("proj_c")].active
        check graph.pkgs[nc.createUrl("proj_d")].active

        check $graph.root.activeVersion == "#head@-"
        check $graph.pkgs[nc.createUrl("proj_a")].activeVersion == $findCommit("proj_a", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_b")].activeVersion == $findCommit("proj_b", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_c")].activeVersion == $findCommit("proj_c", "1.2.0")
        check $graph.pkgs[nc.createUrl("proj_d")].activeVersion == $findCommit("proj_d", "1.0.0")

        # let graph2 = loadJson("graph-solved.json")

        let jnRoot = toJson(graph.root)
        var graphRoot: Package
        graphRoot.fromJson(jnRoot)
        echo "graphRoot: ", $graphRoot.toJson(ToJsonOptions(enumMode: joptEnumString))

        # check graph.toJson(ToJsonOptions(enumMode: joptEnumString)) == graph2.toJson(ToJsonOptions(enumMode: joptEnumString))

  test "expand using http urls with link files":
      setAtlasVerbosity(Warning)
      withDir "tests/ws_link_integration":
        removeDir("deps")
        project(paths.getCurrentDir())
        context().flags = {ListVersions}
        context().defaultAlgo = SemVer

        createDir("deps")
        writeFile("deps" / "atlas.config", dedent"""
        {
          "deps": "deps",
          "nameOverrides": {
            "proj_a": "https://example.com/buildGraph/proj_a",
            "proj_b": "https://example.com/buildGraph/proj_b",
            "proj_c": "https://example.com/buildGraph/proj_c",
            "proj_d": "https://example.com/buildGraph/proj_d"
          }
        }
        """)

        expectedVersionWithGitTags()
        let dir = paths.getCurrentDir().absolutePath

        check project() == paths.getCurrentDir()

        ## Link the deps!
        atlasRun(@["link", "../ws_link_semver"])

        let depsDir = project() / Path"deps"
        let linkedNimble = (project() / Path"../ws_link_semver" / Path"ws_link_semver.nimble").absolutePath
        let linkFiles = @[
          depsDir / Path"proj_a.nimble-link",
          depsDir / Path"proj_b.nimble-link",
          depsDir / Path"proj_c.nimble-link",
          depsDir / Path"proj_d.nimble-link",
          depsDir / Path"ws_link_semver.nimble-link"
        ]
        for linkFile in linkFiles:
          check fileExists($linkFile)

        let depsRepos = @[
          depsDir / Path"proj_a",
          depsDir / Path"proj_b",
          depsDir / Path"proj_c",
          depsDir / Path"proj_d",
          depsDir / Path"ws_link_semver"
        ]
        for depsRepo in depsRepos:
          check not dirExists($depsRepo)
          check not fileExists($depsRepo)

        let linkLines = readFile($(depsDir / Path"ws_link_semver.nimble-link")).splitLines()
        check linkLines.len == 2
        check linkLines[0] == $linkedNimble
        check Path(linkLines[1]).absolutePath == project().absolutePath

  test "link precheck detects existing dependency by URL":
      withDir "tests/ws_link_integration":
        let nimbleFile = Path"link_precheck.nimble"
        writeFile($nimbleFile, dedent"""
        requires "https://example.com/someuser/ws_link_semver"
        """)
        let linkedNimble = (paths.getCurrentDir() /
          Path"../ws_link_semver/ws_link_semver.nimble").absolutePath
        let linkUri = toPkgUriRaw(parseUri("link://" & $linkedNimble))

        check hasNimbleRequirement(nimbleFile, linkUri)

        removeFile($nimbleFile)

  test "link precheck detects forge alias dependency in feature block":
      withDir "tests/ws_link_integration":
        let nimbleFile = Path"link_feature_precheck.nimble"
        defer:
          removeFile($nimbleFile)
        writeFile($nimbleFile, dedent"""
        feature "SiWin":
          requires "gh:elcritch/siwin"
        """)

        let linkedNimble =
          (paths.getCurrentDir() / Path"siwin.nimble").absolutePath
        let linkUri = toPkgUriRaw(parseUri("link://" & $linkedNimble))
        let forgeUri = createUrlSkipPatterns("gh:elcritch/siwin")

        check $forgeUri == "https://github.com/elcritch/siwin"
        check hasNimbleRequirement(nimbleFile, linkUri)

        var nc = createNimbleContext()
        nc.put("siwin", linkUri)
        patchNimbleFile(nc, nimbleFile, "siwin")

        let info = extractRequiresInfo(nimbleFile)
        check info.requires.len == 0
        check info.features["SiWin"] == @["gh:elcritch/siwin"]

  test "link explains how to upgrade a project without an activation cache":
      withDir "tests/ws_link_integration":
        let linkedNimble = (paths.getCurrentDir() /
          Path"../ws_link_semver/ws_link_semver.nimble").absolutePath
        let activeCache = activationCacheFileFor(linkedNimble)
        let oldCache = Path($activeCache & ".test-backup")
        let legacyCache = linkedNimble.parentDir() / Path"deps/atlas.cache.json"
        let oldLegacyCache = Path($legacyCache & ".test-backup")
        let savedNimble = readFile("ws_link_integration.nimble")
        let hadActiveCache = fileExists($activeCache)
        let hadLegacyCache = fileExists($legacyCache)
        defer:
          writeFile("ws_link_integration.nimble", savedNimble)
          if hadActiveCache and fileExists($oldCache):
            moveFile($oldCache, $activeCache)
          if hadLegacyCache and fileExists($oldLegacyCache):
            moveFile($oldLegacyCache, $legacyCache)
          elif fileExists($legacyCache):
            removeFile($legacyCache)

        if fileExists($oldCache):
          removeFile($oldCache)
        if fileExists($oldLegacyCache):
          removeFile($oldLegacyCache)
        if hadActiveCache:
          moveFile($activeCache, $oldCache)
        if hadLegacyCache:
          moveFile($legacyCache, $oldLegacyCache)
        writeFile($legacyCache, "{}")

        try:
          atlasRun(@["link", "../ws_link_semver"])
          check false
        except AtlasFatalError as err:
          check err.msg.contains("linked project has no current activation cache")
          check err.msg.contains("Run `atlas install`")
          check err.msg.contains("retry `atlas link`")
        check readFile("ws_link_integration.nimble") == savedNimble

  test "expand using link files part 2":
      setAtlasVerbosity(Warning)
      withDir "tests/ws_link_integration":
        project(paths.getCurrentDir())
        context().flags = {ListVersions}
        context().defaultAlgo = SemVer

        expectedVersionWithGitTags()
        readConfig()

        var nc = createNimbleContext()
        var graph = project().loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        checkpoint "\tgraph:\n" & $graph.toJson(ToJsonOptions(enumMode: joptEnumString))

        let config = readConfigFile(getProjectConfig())
        echo "config: ", $config
        check project() == paths.getCurrentDir()
        check config.nameOverrides.len == 5
        check config.nameOverrides["ws_link_semver"] == toWindowsFileUrl("link://" & $absolutePath($project() /../ "ws_link_semver" / "ws_link_semver.nimble"))

        # let form = graph.toFormular(SemVer)
        # context().flags.incl DumpGraphs
        # var sol: Solution
        # solve(graph, form)

        proc checkHead(pkg: Package) =
          check pkg.isLocalOnly
          let keys = pkg.versions.keys().toSeq()
          check keys.len == 1
          check keys[0].vtag.v.isHead

        checkHead graph.pkgs[nc.createUrl("ws_link_semver")]
        checkHead graph.pkgs[nc.createUrl("proj_a")]
        checkHead graph.pkgs[nc.createUrl("proj_b")]
        checkHead graph.pkgs[nc.createUrl("proj_c")]
        checkHead graph.pkgs[nc.createUrl("proj_d")]

  test "link --only resolves the linked project's requirements locally":
    let linked = paths.getCurrentDir() / Path"tests/ws_link_semver"
    let workspace = createTempDir("atlas-link-only-", "")
    defer: removeDir(workspace)
    withDir workspace:
      createDir("deps/.cache")
      writeFile("deps/.cache/packages.json", "[]\n")
      writeFile("atlas.config", """
{
  "deps": "deps",
  "nameOverrides": {"proj$+": "https://example.com/buildGraph/proj$#"}
}
""")
      writeFile("consumer.nimble", "version = \"1.0.0\"\n")

      setContext(AtlasContext())
      resetAtlasReporter()
      atlasRun(@["link", "--only", "--noexec", "--proxy=http://localhost:4242/",
                 "--dumbProxy", $linked])

      check atlasErrors() == 0
      check toSeq(walkFiles("deps/*.nimble-link")) == @["deps" / "ws_link_semver.nimble-link"]
      check dirExists("deps/proj_a/.git")
      check dirExists("deps/proj_b/.git")
      let config = readFile("nim.cfg")
      check "ws_link_semver" in config
      check "deps/proj_a" in config.replace('\\', '/')

  test "link --only accepts a project without an activation cache":
    let workspace = createTempDir("atlas-link-only-uncached-", "")
    defer: removeDir(workspace)
    let linked = workspace / "linked"
    let consumer = workspace / "consumer"
    createDir(linked / "src")
    writeFile(linked / "linked.nimble", "version = \"1.0.0\"\nsrcDir = \"src\"\n")
    createDir(consumer / "deps/.cache")
    writeFile(consumer / "deps/.cache/packages.json", "[]\n")
    writeFile(consumer / "consumer.nimble", "version = \"1.0.0\"\n")

    withDir consumer:
      setContext(AtlasContext())
      resetAtlasReporter()
      atlasRun(@["link", "--only", "--noexec", linked])

      check atlasErrors() == 0
      let linkLines = readFile("deps/linked.nimble-link").splitLines()
      check linkLines == @[linked / "linked.nimble", linked / "src"]
      check "linked/src" in readFile("nim.cfg").replace('\\', '/')
