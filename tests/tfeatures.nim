# Small program that runs the test cases

import std / [strutils, os, uri, jsonutils, json, tables, sequtils, sets, tempfiles, unittest]
import std/terminal

import basic/[sattypes, context, reporters, pkgurls, compiledpatterns, versions]
from basic/gitops import getCanonicalUrl, remoteNameFromGitUrl
import basic/configutils
import basic/[deptypes, nimblecontext, deptypesjson]
import dependencies
import depgraphs
import integration_test_utils
import atlas, confighandler

ensureGitHttpServer()

proc addFixtureReleaseTag(tag: string) =
  # The fixture extends the releases advertised by the test remote.
  let remote = remoteNameFromGitUrl(getCanonicalUrl(Path"."))
  doAssert remote.len > 0
  exec "git update-ref " & quoteShell("refs/atlas/tags/" & remote & "/" & tag) & " HEAD"

proc setupProjTest() =
  withDir "deps" / "proj_a":
    writeFile("proj_a.nimble", dedent"""
    requires "proj_b >= 1.1.0"
    feature "testing":
      requires "proj_feature_dep >= 1.0.0"
    """)
    exec "git commit -a -m \"feat: add proj_a.nimble\""
    addFixtureReleaseTag("v1.2.0")

  removeDir "proj_feature_dep"
  createDir "proj_feature_dep"
  withDir "proj_feature_dep":
    writeFile("proj_feature_dep.nimble", dedent"""
    version "1.0.0"
    """)
    exec "git init"
    exec "git add proj_feature_dep.nimble"
    exec "git commit -m \"feat: add proj_feature_dep.nimble\""
    exec "git tag v1.0.0"

proc isProjFeatureDep(pkg: Package): bool =
  result =
    pkg.url.projectName == "proj_feature_dep" or
    pkg.url.shortName == "proj_feature_dep" or
    ($pkg.ondisk).splitPath().tail == "proj_feature_dep"

suite "test features":
  setup:
    resetAtlasReporter()
    # setAtlasVerbosity(Trace)
    context().nameOverrides = Patterns()
    context().urlOverrides = Patterns()
    context().proxy = parseUri "http://localhost:4242"
    context().flags.incl DumbProxy
    context().depsDir = Path "deps"
    setAtlasErrorsColor(fgMagenta)
  teardown:
    resetAtlasReporter()

  test "setup and test target project":
      # setAtlasVerbosity(Info)
      setAtlasVerbosity(Error)
      withDir "tests/ws_features":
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
        # nc.put("proj_feature_dep", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_feature_dep"))
        nc.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

        check nc.lookup("proj_a").projectName == "proj_a"

        let dir = paths.getCurrentDir().absolutePath

        var graph0 = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)
        writeDepGraph(graph0)

        setupProjTest()

  test "setup and test target project":
      # setAtlasVerbosity(Info)
      setAtlasVerbosity(Trace)
      withDir "tests/ws_features":
        # removeDir("deps")
        project(paths.getCurrentDir())
        context().flags = {ListVersions}
        context().defaultAlgo = SemVer
        context().flags.incl DumpFormular

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))
        # nc.put("proj_feature_dep", toPkgUriRaw(parseUri "deps/proj_feature_dep_git"))
        nc.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

        check nc.lookup("proj_a").projectName == "proj_a"

        let dir = paths.getCurrentDir().absolutePath

        var graph = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=true)
        writeDepGraph(graph)

        # checkpoint "\tgraph:\n" & $graph.toJson(ToJsonOptions(enumMode: joptEnumString))

        # check false

        # let form = graph.toFormular(SemVer)
        # context().flags.incl DumpGraphs
        # var sol: Solution
        # solve(graph, form)

        check graph.root.active
        check graph.pkgs[nc.createUrl("proj_a")].active
        check graph.pkgs[nc.createUrl("proj_b")].active
        check graph.pkgs[nc.createUrl("proj_c")].active
        check graph.pkgs[nc.createUrl("proj_d")].active
        check graph.pkgs[nc.createUrl("proj_feature_dep")].active

        check $graph.root.activeVersion == "#head@-"
        # check $graph.pkgs[nc.createUrl("proj_a")].activeVersion == $findCommit("proj_a", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_a")].activeVersion.vtag.version == "1.2.0"
        check $graph.pkgs[nc.createUrl("proj_b")].activeVersion == $findCommit("proj_b", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_c")].activeVersion == $findCommit("proj_c", "1.2.0")
        check $graph.pkgs[nc.createUrl("proj_d")].activeVersion == $findCommit("proj_d", "1.0.0")
        check $graph.pkgs[nc.createUrl("proj_feature_dep")].activeVersion.vtag.version == "1.0.0"

        # let graph2 = loadJson("graph-solved.json")

        let jnRoot = toJson(graph.root)
        var graphRoot: Package
        graphRoot.fromJson(jnRoot)
        echo "graphRoot: ", $graphRoot.toJson(ToJsonOptions(enumMode: joptEnumString))

        let treeOutput = formatSelectedDepsTree(toActivationCache(graph))
        check treeOutput.startsWith("ws_features ")
        check "\n\\-- proj_a " in treeOutput
        check "proj_feature_dep " in treeOutput

        # check graph.toJson(ToJsonOptions(enumMode: joptEnumString)) == graph2.toJson(ToJsonOptions(enumMode: joptEnumString))

suite "test global features":
  setup:
    resetAtlasReporter()
    # setAtlasVerbosity(Trace)
    context().nameOverrides = Patterns()
    context().urlOverrides = Patterns()
    context().proxy = parseUri "http://localhost:4242"
    context().flags.incl DumbProxy
    context().depsDir = Path "deps"
    setAtlasErrorsColor(fgMagenta)
  teardown:
    resetAtlasReporter()

  test "setup and test target project":
      # setAtlasVerbosity(Info)
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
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
        # nc.put("proj_feature_dep", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_feature_dep"))
        nc.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

        check nc.lookup("proj_a").projectName == "proj_a"

        let dir = paths.getCurrentDir().absolutePath

        var graph0 = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)
        writeDepGraph(graph0)

        setupProjTest()

  test "setup and test target project":
      # setAtlasVerbosity(Info)
      setAtlasVerbosity(Trace)
      withDir "tests/ws_features_global":
        # removeDir("deps")
        project(paths.getCurrentDir())
        context().flags = {ListVersions}
        context().defaultAlgo = SemVer
        context().flags.incl DumpFormular
        context().features.incl "features.proj_a.testing"

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))
        # nc.put("proj_feature_dep", toPkgUriRaw(parseUri "deps/proj_feature_dep_git"))
        nc.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

        check nc.lookup("proj_a").projectName == "proj_a"

        let dir = paths.getCurrentDir().absolutePath

        var graph = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=true)
        writeDepGraph(graph)

        # checkpoint "\tgraph:\n" & $graph.toJson(ToJsonOptions(enumMode: joptEnumString))

        # check false

        # let form = graph.toFormular(SemVer)
        # context().flags.incl DumpGraphs
        # var sol: Solution
        # solve(graph, form)

        check graph.root.active
        check graph.pkgs[nc.createUrl("proj_a")].active
        check graph.pkgs[nc.createUrl("proj_b")].active
        check graph.pkgs[nc.createUrl("proj_c")].active
        check graph.pkgs[nc.createUrl("proj_d")].active
        check nc.createUrl("proj_feature_dep") in graph.pkgs 
        check graph.pkgs[nc.createUrl("proj_feature_dep")].active

        check $graph.root.activeVersion == "#head@-"
        # check $graph.pkgs[nc.createUrl("proj_a")].activeVersion == $findCommit("proj_a", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_a")].activeVersion.vtag.version == "1.2.0"
        check $graph.pkgs[nc.createUrl("proj_b")].activeVersion == $findCommit("proj_b", "1.1.0")
        check $graph.pkgs[nc.createUrl("proj_c")].activeVersion == $findCommit("proj_c", "1.2.0")
        check $graph.pkgs[nc.createUrl("proj_d")].activeVersion == $findCommit("proj_d", "1.0.0")
        check $graph.pkgs[nc.createUrl("proj_feature_dep")].activeVersion.vtag.version == "1.0.0"

        # let graph2 = loadJson("graph-solved.json")

        let jnRoot = toJson(graph.root)
        var graphRoot: Package
        graphRoot.fromJson(jnRoot)
        echo "graphRoot: ", $graphRoot.toJson(ToJsonOptions(enumMode: joptEnumString))

        # check graph.toJson(ToJsonOptions(enumMode: joptEnumString)) == graph2.toJson(ToJsonOptions(enumMode: joptEnumString))

  test "atlasRun install activates package feature deps from --feature":
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
        removeDir("deps")
        removeDir("proj_feature_dep")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let dir = paths.getCurrentDir().absolutePath
        discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        let featureDepPath = (paths.getCurrentDir() / Path"proj_feature_dep").absolutePath
        createDir($featureDepPath)
        withDir $featureDepPath:
          writeFile("proj_feature_dep.nimble", dedent"""
          version "1.0.0"
          """)
          exec "git init"
          exec "git add proj_feature_dep.nimble"
          exec "git commit -m \"feat: add proj_feature_dep.nimble\""
          exec "git tag v1.0.0"

        withDir "deps" / "proj_a":
          writeFile("proj_a.nimble", dedent"""
          name = "declared_proj_a"
          requires "proj_b >= 1.1.0"
          feature "Test_Ing":
            requires "$1 >= 1.0.0"
          """ % [toWindowsFileUrl("file://" & $featureDepPath)])
          exec "git add proj_a.nimble"
          exec "git commit -m \"feat: add proj_a feature dep for atlasRun test\""
          addFixtureReleaseTag("v1.2.0")

        setContext(AtlasContext())
        atlasRun(@[
          "--deps=deps",
          "--proxy=http://localhost:4242/",
          "--dumbproxy",
          "--feature:proj_a.testing",
          "install"
        ])

        check dirExists("deps" / "proj_feature_dep")
        let nimCfg = readFile("nim.cfg")
        check "deps/proj_feature_dep" in nimCfg
        check "features.declared_proj_a.Test_Ing" in nimCfg
        check "feature.declared_proj_a.Test_Ing" in nimCfg
        check fileExists("deps" / ".cache" / "atlas.active.json")
        check not fileExists("deps" / "atlas.cache.json")

        let cache = loadActivationCache((paths.getCurrentDir() / Path"ws_features_global.nimble").absolutePath)
        let featurePkgs = cache.packages.filterIt(
          it.url.projectName == "proj_feature_dep" or
          it.url.shortName == "proj_feature_dep" or
          ($it.ondisk).splitPath().tail == "proj_feature_dep"
        )
        check featurePkgs.len == 1
        if featurePkgs.len == 1:
          check featurePkgs[0].version.startsWith("1.0.0@")

        let depsOutput = formatSelectedDeps(cache)
        check "proj_a " in depsOutput
        check "proj_feature_dep " in depsOutput

  test "atlasRun install activates package feature deps from --features":
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
        removeDir("deps")
        removeDir("proj_feature_dep")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let dir = paths.getCurrentDir().absolutePath
        discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        let featureDepPath = (paths.getCurrentDir() / Path"proj_feature_dep").absolutePath
        createDir($featureDepPath)
        withDir $featureDepPath:
          writeFile("proj_feature_dep.nimble", dedent"""
          version "1.0.0"
          """)
          exec "git init"
          exec "git add proj_feature_dep.nimble"
          exec "git commit -m \"feat: add proj_feature_dep.nimble\""
          exec "git tag v1.0.0"

        withDir "deps" / "proj_a":
          writeFile("proj_a.nimble", dedent"""
          requires "proj_b >= 1.1.0"
          feature "testing":
            requires "$1 >= 1.0.0"
          feature "marker":
            discard
          """ % [toWindowsFileUrl("file://" & $featureDepPath)])
          exec "git add proj_a.nimble"
          exec "git commit -m \"feat: add proj_a feature deps for --features test\""
          addFixtureReleaseTag("v1.2.0")

        setContext(AtlasContext())
        atlasRun(@[
          "--deps=deps",
          "--proxy=http://localhost:4242/",
          "--dumbproxy",
          "--features:proj_a.testing,proj_a.marker",
          "install"
        ])

        check dirExists("deps" / "proj_feature_dep")
        let nimCfg = readFile("nim.cfg")
        check "deps/proj_feature_dep" in nimCfg
        check "features.proj_a.testing" in nimCfg
        check "features.proj_a.marker" in nimCfg

  test "atlasRun install scopes --allFeatures to the root package":
    setAtlasVerbosity(Error)
    let workspace = createTempDir("atlas-all-features-", "")
    defer: removeDir(workspace)
    let root = workspace / "root"

    for (name, contents) in [
        ("root_extra", "version = \"1.0.0\"\n"),
        ("dep_extra", "version = \"1.0.0\"\n"),
        ("dependency", dedent"""
          version = "1.0.0"
          feature "marker":
            discard
          feature "testing":
            requires "file://./repos/dep_extra >= 1.0.0"
          """)]:
      let repo = root / "repos" / name
      createDir(repo)
      withDir repo:
        writeFile(name & ".nimble", contents)
        exec "git init -q"
        exec "git add ."
        exec "git commit -qm initial"
        exec "git tag v1.0.0"

    createDir(root / "deps" / ".cache")
    withDir root:
      writeFile("deps" / ".cache" / "packages.json", "[]\n")
      # Windows temp paths can contain '~', a Nimble version operator.
      writeFile("root.nimble", dedent"""
        requires "file://./repos/dependency >= 1.0.0[marker]"
        feature "testing":
          requires "file://./repos/root_extra >= 1.0.0"
        feature "empty":
          discard
        """)

      setContext(AtlasContext())
      atlasRun(@["install", "--allFeatures", "--noexec"])
      require atlasErrors() == 0

      let nimCfg = readFile("nim.cfg")
      check "features.root.testing" in nimCfg
      check "features.root.empty" in nimCfg
      check "deps/root_extra" in nimCfg
      check "features.dependency.marker" in nimCfg
      check "features.dependency.testing" notin nimCfg
      check not dirExists("deps" / "dep_extra")

      setContext(AtlasContext())
      atlasRun(@["install", "--allFeatures", "--feature=dependency.testing", "--noexec"])
      require atlasErrors() == 0

      let explicitCfg = readFile("nim.cfg")
      check "features.root.testing" in explicitCfg
      check "features.dependency.testing" in explicitCfg
      check "deps/dep_extra" in explicitCfg

  test "requires dependency feature activates empty feature declaration":
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
        removeDir("deps")

        let rootNimble = "ws_features_global.nimble"
        let originalRootNimble = readFile(rootNimble)
        defer:
          writeFile(rootNimble, originalRootNimble)

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy, NoExec}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let dir = paths.getCurrentDir().absolutePath
        discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        withDir "deps" / "proj_a":
          writeFile("proj_a.nimble", dedent"""
          requires "proj_b >= 1.1.0"
          feature "marker":
            discard
          """)
          exec "git add proj_a.nimble"
          exec "git commit -m \"feat: add empty marker feature\""
          addFixtureReleaseTag("v1.2.0")

        writeFile(rootNimble, "requires \"proj_a[marker]\"\n")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy, NoExec}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        var nc2 = createNimbleContext()
        nc2.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc2.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc2.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc2.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let graph = dir.loadWorkspace(nc2, AllReleases, onClone=DoClone, doSolve=true)
        check graph.pkgs[nc2.createUrl("proj_a")].activeFeatures == @["marker"]

        let (_, features) = graph.activateGraph()
        check "features.proj_a.marker" in features

  test "parse features from nim.cfg":
      withDir "tests/ws_features_global":
        writeFile("nim.cfg", dedent"""
        --define:"features.proj_a.testing"
        -d:features.proj_b.extra
        --define:"feature.proj_c.legacy"
        --define:"not_a_feature"
        """)

        check parseNimCfgFeatures(CfgPath paths.getCurrentDir()).toHashSet ==
          ["features.proj_a.testing", "features.proj_b.extra",
           "features.proj_c.legacy"].toHashSet

  test "atlasRun install keeps features from nim.cfg with -k":
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
        removeDir("deps")
        removeDir("proj_feature_dep")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let dir = paths.getCurrentDir().absolutePath
        discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        let featureDepPath = (paths.getCurrentDir() / Path"proj_feature_dep").absolutePath
        createDir($featureDepPath)
        withDir $featureDepPath:
          writeFile("proj_feature_dep.nimble", dedent"""
          version "1.0.0"
          """)
          exec "git init"
          exec "git add proj_feature_dep.nimble"
          exec "git commit -m \"feat: add proj_feature_dep.nimble\""
          exec "git tag v1.0.0"

        withDir "deps" / "proj_a":
          writeFile("proj_a.nimble", dedent"""
          requires "proj_b >= 1.1.0"
          feature "testing":
            requires "$1 >= 1.0.0"
          """ % [toWindowsFileUrl("file://" & $featureDepPath)])
          exec "git add proj_a.nimble"
          exec "git commit -m \"feat: add proj_a feature dep for keepFeatures test\""
          addFixtureReleaseTag("v1.2.0")

        writeFile("nim.cfg", dedent"""
        --define:"features.proj_a.testing"
        """)

        setContext(AtlasContext())
        atlasRun(@[
          "--deps=deps",
          "--proxy=http://localhost:4242/",
          "--dumbproxy",
          "-k",
          "install"
        ])

        check dirExists("deps" / "proj_feature_dep")
        check "deps/proj_feature_dep" in readFile("nim.cfg")

  test "atlasRun install drops saved features for a removed dependency":
    setAtlasVerbosity(Error)
    let workspace = createTempDir("atlas-keep-features-", "")
    defer: removeDir(workspace)
    let component = workspace / "repos" / "sample-component"
    createDir(component)
    withDir component:
      writeFile("sample_component.nimble", dedent"""
        name = "sample_component"
        version = "1.0.0"
        feature "extras":
          discard
        """)
      exec "git init -q"
      exec "git add sample_component.nimble"
      exec "git commit -qm initial"
      exec "git tag v1.0.0"

    withDir workspace:
      createDir("deps" / ".cache")
      writeFile("deps" / ".cache" / "packages.json", "[]\n")
      let rootFeatures = dedent"""
        feature "preview":
          discard
        feature "async_io":
          discard
        """
      writeFile("root.nimble", "requires \"file://./repos/sample-component >= 1.0.0 [extras]\"\n" &
        rootFeatures)
      writeFile("nim.cfg", "--define:localSetting\n")

      setContext(AtlasContext())
      atlasRun(@["install", "--features:preview,async_io", "--noexec"])
      require atlasErrors() == 0
      let initialCfg = readFile("nim.cfg")
      check "features.sample_component.extras" in initialCfg
      check "feature.sample_component.extras" in initialCfg

      writeFile("root.nimble", rootFeatures)
      setContext(AtlasContext())
      atlasRun(@["install", "-k", "--feature:sample_component.extras", "--noexec"])
      check atlasErrors() == 1
      check readFile("nim.cfg") == initialCfg

      resetAtlasReporter()
      setContext(AtlasContext())
      atlasRun(@["install", "-k", "--noexec"])
      require atlasErrors() == 0
      let updatedCfg = readFile("nim.cfg")
      check "features.sample_component.extras" notin updatedCfg
      check "feature.sample_component.extras" notin updatedCfg
      check "--define:localSetting" in updatedCfg
      check "features.root.preview" in updatedCfg
      check "features.root.async_io" in updatedCfg

  test "broken feature does not block other selected features":
      setAtlasVerbosity(Error)
      withDir "tests/ws_features_global":
        removeDir("deps")
        removeDir("proj_feature_dep")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy, ListVersions}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

        expectedVersionWithGitTags()
        var nc = createNimbleContext()
        nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let dir = paths.getCurrentDir().absolutePath
        discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)

        let featureDepPath = (paths.getCurrentDir() / Path"proj_feature_dep").absolutePath
        createDir($featureDepPath)
        withDir $featureDepPath:
          writeFile("proj_feature_dep.nimble", dedent"""
          version "1.0.0"
          """)
          exec "git init"
          exec "git add proj_feature_dep.nimble"
          exec "git commit -m \"feat: add proj_feature_dep.nimble\""
          exec "git tag v1.0.0"

        withDir "deps" / "proj_a":
          writeFile("proj_a.nimble", dedent"""
          requires "proj_b >= 1.1.0"
          feature "testing":
            requires "$1 >= 1.0.0"
          feature "broken":
            requires "proj_b >= 9.9.9"
          """ % [toWindowsFileUrl("file://" & $featureDepPath)])
          exec "git add proj_a.nimble"
          exec "git commit -m \"feat: add mixed valid/broken features for solver test\""
          addFixtureReleaseTag("v1.2.0")

        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy, ListVersions}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        context().features.incl "features.proj_a.testing"
        context().features.incl "features.proj_a.broken"
        project(paths.getCurrentDir())

        var nc2 = createNimbleContext()
        nc2.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
        nc2.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
        nc2.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
        nc2.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

        let graph = dir.loadWorkspace(nc2, AllReleases, onClone=DoClone, doSolve=true)
        let featurePkgs = graph.pkgs.values().toSeq().filterIt(it.isProjFeatureDep())
        check featurePkgs.len == 1
        if featurePkgs.len == 1:
          check featurePkgs[0].active
          check not featurePkgs[0].activeVersion.isNil
          check $featurePkgs[0].activeVersion.vtag.version == "1.0.0"

  test "feature requested states: missing, satisfiable, unsatisfiable":
    setAtlasVerbosity(Error)
    withDir "tests/ws_features_global":
      let rootNimble = "ws_features_global.nimble"
      let originalRootNimble = readFile(rootNimble)
      defer:
        writeFile(rootNimble, originalRootNimble)

      proc resetFeatureTestContext() =
        setContext(AtlasContext())
        context().nameOverrides = Patterns()
        context().urlOverrides = Patterns()
        context().proxy = parseUri "http://localhost:4242"
        context().flags = {DumbProxy}
        context().depsDir = Path "deps"
        context().defaultAlgo = SemVer
        project(paths.getCurrentDir())

      proc runInstallWithFeature(featureArg: string): int =
        resetFeatureTestContext()
        let errorsBefore = atlasErrors()
        atlasRun(@[
          "--deps=deps",
          "--proxy=http://localhost:4242/",
          "--dumbproxy",
          "--feature:" & featureArg,
          "install"
        ])
        atlasErrors() - errorsBefore

      # 1) Feature missing from selected root nimble release: no error.
      if dirExists("deps"):
        removeDir("deps")
      writeFile(rootNimble, dedent"""
      requires "proj_a"
      """)
      check runInstallWithFeature("siwin") == 0

      # 2) Feature declared and satisfiable: no error.
      if dirExists("deps"):
        removeDir("deps")
      writeFile(rootNimble, dedent"""
      requires "proj_a"
      feature "siwin":
        requires "proj_a >= 1.1.0"
      """)
      check runInstallWithFeature("siwin") == 0

      # 3) Feature declared but unsatisfiable: must produce an error.
      if dirExists("deps"):
        removeDir("deps")
      writeFile(rootNimble, dedent"""
      requires "proj_a"
      feature "siwin":
        requires "proj_a >= 9.9.9"
      """)
      check runInstallWithFeature("siwin") > 0

      # 4) Root dev and patch features activate without CLI flags and use the
      # declared package name in compiler defines.
      if dirExists("deps"):
        removeDir("deps")
      writeFile(rootNimble, dedent"""
      name = "declared_root"
      dev:
        requires "proj_a >= 1.1.0"
      feature "patch":
        requires "proj_a >= 1.1.0"
      """)
      resetFeatureTestContext()
      let errorsBefore = atlasErrors()
      atlasRun(@[
        "--deps=deps",
        "--proxy=http://localhost:4242/",
        "--dumbproxy",
        "install"
      ])
      check atlasErrors() == errorsBefore
      check dirExists("deps" / "proj_a")
      let nimCfg = readFile("nim.cfg")
      for feature in ["dev", "patch"]:
        check "features.declared_root." & feature in nimCfg
        check "feature.declared_root." & feature in nimCfg

  test "unsat root dependency should not trigger lazy historical retry":
    ## Expected behavior:
    ## - root unsat for a non-lazy requirement should error immediately
    ## - lazy deps should remain deferred (retrying them cannot satisfy root)
    ##
    ## This test currently fails and documents the desired fix.
    setAtlasVerbosity(Error)
    withDir "tests/ws_features_global":
      removeDir("deps")

      let rootNimble = "ws_features_global.nimble"
      let originalRootNimble = readFile(rootNimble)
      defer:
        writeFile(rootNimble, originalRootNimble)

      setContext(AtlasContext())
      context().nameOverrides = Patterns()
      context().urlOverrides = Patterns()
      context().proxy = parseUri "http://localhost:4242"
      context().flags = {DumbProxy}
      context().depsDir = Path "deps"
      context().defaultAlgo = SemVer
      project(paths.getCurrentDir())

      expectedVersionWithGitTags()
      var nc = createNimbleContext()
      nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
      nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
      nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
      nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))

      # Force an unsatisfiable non-lazy root requirement.
      writeFile(rootNimble, "requires \"proj_a >= 9.9.9\"\n")

      let dir = paths.getCurrentDir().absolutePath
      let errorsBefore = atlasErrors()
      let warningsBefore = atlasReporter.warnings
      let graph = dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=true)
      let errorsAfter = atlasErrors()

      check errorsAfter > errorsBefore
      check atlasReporter.warnings > warningsBefore
      check not graph.root.active

      # Desired behavior: keep lazy deps deferred on UNSAT caused by non-lazy deps.
      let projBUrl = nc.createUrl("proj_b")
      check projBUrl in graph.pkgs
      if projBUrl in graph.pkgs:
        check graph.pkgs[projBUrl].state == LazyDeferred

  test "unsat retry should not load feature deps for unselected features":
    setAtlasVerbosity(Error)
    withDir "tests/ws_features_global":
      removeDir("deps")
      removeDir("proj_feature_dep")

      let rootNimble = "ws_features_global.nimble"
      let originalRootNimble = readFile(rootNimble)
      defer:
        writeFile(rootNimble, originalRootNimble)

      setContext(AtlasContext())
      context().nameOverrides = Patterns()
      context().urlOverrides = Patterns()
      context().proxy = parseUri "http://localhost:4242"
      context().flags = {DumbProxy}
      context().depsDir = Path "deps"
      context().defaultAlgo = SemVer
      project(paths.getCurrentDir())

      expectedVersionWithGitTags()
      var nc = createNimbleContext()
      nc.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
      nc.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
      nc.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
      nc.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))
      nc.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

      let dir = paths.getCurrentDir().absolutePath
      discard dir.loadWorkspace(nc, AllReleases, onClone=DoClone, doSolve=false)
      setupProjTest()

      # Force a global version conflict (not a hard non-lazy "no matching release").
      writeFile(rootNimble, dedent"""
      requires "proj_a >= 1.1.0"
      requires "proj_b <= 1.0.0"
      """)

      setContext(AtlasContext())
      context().nameOverrides = Patterns()
      context().urlOverrides = Patterns()
      context().proxy = parseUri "http://localhost:4242"
      context().flags = {DumbProxy}
      context().depsDir = Path "deps"
      context().defaultAlgo = SemVer
      project(paths.getCurrentDir())

      var nc2 = createNimbleContext()
      nc2.put("proj_a", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_a"))
      nc2.put("proj_b", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_b"))
      nc2.put("proj_c", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_c"))
      nc2.put("proj_d", toPkgUriRaw(parseUri "https://example.com/buildGraph/proj_d"))
      nc2.put("proj_feature_dep", toPkgUriRaw(parseUri(toWindowsFileUrl("file://" & $(ospaths2.getCurrentDir() / "proj_feature_dep").absolutePath))))

      let errorsBefore = atlasErrors()
      let graph = dir.loadWorkspace(nc2, AllReleases, onClone=DoClone, doSolve=true)
      let errorsAfter = atlasErrors()

      check errorsAfter > errorsBefore
      check not graph.root.active
      check not dirExists("deps" / "proj_feature_dep")

      let featureDepUrl = nc2.createUrl("proj_feature_dep")
      check featureDepUrl in graph.pkgs
      if featureDepUrl in graph.pkgs:
        check graph.pkgs[featureDepUrl].state == LazyDeferred
