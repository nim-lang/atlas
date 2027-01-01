#
#           Atlas Package Cloner
#        (c) Copyright 2023 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

import std / [os, uri, paths, files, tables, sets, strutils]
import versions, parse_requires, compiledpatterns, reporters

export reporters

const
  UnitTests* = defined(atlasUnitTests)
  TestsDir* = "atlas/tests"

const
  AtlasProjectConfig = Path"atlas.config"
  DefaultPackagesSubDir* = Path".packages"
  DefaultCachesSubDir* = Path".cache"
  DefaultNimbleCachesSubDir* = Path"_nimbles"
  DefaultParallelCloneWorkers* = 6
  FeatureDefinePrefix* = "features."
  LegacyFeatureDefinePrefix* = "feature."


type
  CfgPath* = distinct string # put into a config `--path:"../x"`

  NimEnvConfig* = object
    ## The source revision used to build a Nim environment.
    url*, gitRef*, sha*: string

  SemVerField* = enum
    major, minor, patch

  CloneStatus* = enum
    Ok, NotFound, OtherError

  HeadFetchState* = enum
    hfPending, hfRetry, hfFinished

  Flag* = enum
    KeepCommits
    CfgHere
    KeepNimEnv
    BinaryNimEnv
    SourceNimEnv
    GitHubPath
    KeepWorkspace
    ShowGraph
    AutoEnv
    NoExec
    UpdateRepos
    PackagesGit
    ListVersions
    ListVersionsOff
    GlobalWorkspace
    ManualProjectArg
    ShallowClones
    IgnoreGitRemoteUrls
    IgnoreErrors
    DumpFormular
    DumpGraphs
    DumbProxy
    ForceGitToHttps
    NoLazyDeps
    ParallelClones
    UpdateBeforeInstall
    UpdateOnInstallFailure
    KeepFeatures
    AllFeatures
    TreeView
    LinkOnly
    IncludeTagsAndNimbleCommits # include nimble commits and tags in the solver
    NimbleCommitsMax # takes the newest commit for each version

  AtlasContext* = object
    projectDir*: Path = Path"."
    depsDir*: Path = Path"deps"
    confDirOverride*: Path = Path""
    flags*: set[Flag] = {}
    nameOverrides*: Patterns
    urlOverrides*: Patterns
    pkgOverrides*: Table[string, Uri]
    defaultAlgo*: ResolutionAlgorithm = SemVer
    plugins*: PluginInfo
    overridesFile*: Path
    pluginsFile*: Path
    proxy*: Uri
    nimEnvs*: Table[string, NimEnvConfig]
    parallelCloneWorkers*: int = DefaultParallelCloneWorkers
    features*: HashSet[string]
    keptFeatures*: HashSet[string]
    remoteHeadFetches*: Table[(string, string), HeadFetchState]

var
  atlasContext {.threadvar.}: AtlasContext
  atlasContextInitialized {.threadvar.}: bool

proc initAtlasContext() =
  if not atlasContextInitialized:
    atlasContext = AtlasContext()
    atlasContextInitialized = true

proc setContext*(ctx: AtlasContext) =
  atlasContext = ctx
  atlasContextInitialized = true
proc context*(): var AtlasContext =
  initAtlasContext()
  atlasContext

proc project*(): Path =
  initAtlasContext()
  atlasContext.projectDir

proc project*(ws: Path) =
  initAtlasContext()
  atlasContext.projectDir = ws

proc depsDir*(ctx: AtlasContext, relative = false): Path =
  if ctx.depsDir == Path"":
    result = Path""
  elif relative or ctx.depsDir.isAbsolute:
    result = ctx.depsDir
  else:
    result = ctx.projectDir / ctx.depsDir

proc depsDir*(relative = false): Path =
  initAtlasContext()
  depsDir(atlasContext, relative)

proc allFeaturesRequested*(): bool =
  initAtlasContext()
  AllFeatures in atlasContext.flags

func sameFeature*(a, b: string): bool {.inline.} =
  ## Feature names follow Nim's style-insensitive conditional-symbol semantics.
  cmpIgnoreStyle(a, b) == 0

proc findFeature*[T](features: Table[string, T]; name: string): string =
  ## Returns the declared spelling of `name`, or an empty string when missing.
  for declaredName in features.keys():
    if sameFeature(declaredName, name):
      return declaredName

proc containsFeature*(features: HashSet[string]; name: string): bool =
  for feature in features:
    if sameFeature(feature, name):
      return true

proc containsFeature*(features: openArray[string]; name: string): bool =
  for feature in features:
    if sameFeature(feature, name):
      return true

proc addUniqueFeature*(features: var seq[string]; feature: string) =
  if not features.containsFeature(feature):
    features.add feature

func featurePackageName*(declaredName, fallbackName: string): string =
  ## Returns the Nimble package name used in compiler feature symbols.
  if declaredName.len > 0: declaredName
  else: fallbackName

proc hasRequestedFeature*(pkgShortName, pkgProjectName, pkgDeclaredName,
                          pkgName, feature: string; isRoot: bool): bool =
  initAtlasContext()
  if isRoot and (AllFeatures in atlasContext.flags or feature in ["dev", "patch"]):
    return true
  if isRoot and atlasContext.features.containsFeature(feature):
    return true
  for candidate in [pkgShortName, pkgProjectName, pkgDeclaredName, pkgName]:
    if candidate.len > 0:
      let qualified = FeatureDefinePrefix & candidate & "." & feature
      if atlasContext.features.containsFeature(qualified) or
          atlasContext.keptFeatures.containsFeature(qualified):
        return true

proc hasRequestedFeature*(pkgShortName, pkgProjectName, pkgDeclaredName,
                          feature: string; isRoot: bool): bool =
  hasRequestedFeature(pkgShortName, pkgProjectName, pkgDeclaredName, "",
                      feature, isRoot)

proc hasRequestedFeature*(pkgShortName, pkgProjectName, feature: string): bool =
  ## Compatibility overload for callers without release metadata.
  hasRequestedFeature(pkgShortName, pkgProjectName, "", feature, false)

proc packagesDirectory*(): Path =
  depsDir() / DefaultPackagesSubDir

proc cachesDirectory*(): Path =
  depsDir() / DefaultCachesSubDir

proc nimbleCachesDirectory*(): Path =
  depsDir() / DefaultNimbleCachesSubDir

proc depGraphCacheFile*(ctx: AtlasContext): Path =
  ctx.depsDir() / Path"atlas.cache.json"

proc activationCacheFile*(ctx: AtlasContext): Path =
  ctx.depsDir() / DefaultCachesSubDir / Path"atlas.active.json"

proc activationCacheFile*(): Path =
  activationCacheFile(context())

proc relativeToWorkspace*(path: Path): string =
  result = "$project/" & $path.relativePath(project())

proc getProjectConfig*(dir = project()): Path =
  ## prefer project atlas.config if found
  ## otherwise default to one in deps/
  ## the deps path will be the default for auto-created ones
  if context().confDirOverride.len() > 0:
    return context().confDirOverride / AtlasProjectConfig
  result = dir / AtlasProjectConfig
  if fileExists(result): return
  result = depsDir() / AtlasProjectConfig

proc isMainProject*(dir: Path): bool =
  fileExists(getProjectConfig(dir))

proc `==`*(a, b: CfgPath): bool {.borrow.}

proc isGitDir*(path: string): bool =
  if path.len == 0:
    return false
  let gitPath = path / ".git"
  dirExists(gitPath) or fileExists(gitPath)

proc isGitDir*(path: Path): bool =
  isGitDir($(path))
