#
#           Atlas Package Cloner
#        (c) Copyright 2023 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

import std / [os, uri, paths, strutils, json, sets]
import deptypes, nimblecontext, versions, context, reporters, parse_requires, pkgurls

proc addError*(err: var string; nimbleFile: string; msg: string) =
  if err.len > 0: err.add "\n"
  else: err.add "in file: " & nimbleFile & "\n"
  err.add msg

proc processRequirement(nc: var NimbleContext;
                        nimbleFile: Path;
                        req: string;
                        feature: string;
                        result: var NimbleRelease) =
    let (name, reqsByFeatures, _) = extractRequirementName(req)
    let requirement = removeRequirementFeatures(req).strip()
    let (_, _, verIdx) = extractRequirementName(requirement)
    if usesLegacyRequirementFeatureSyntax(req):
      warn nimbleFile, "deprecated dependency feature syntax:", req,
        "; use", requirementWithFeaturesAtEnd(req)

    var url: PkgUrl
    try:
      url = nc.createUrl(name)  # This will handle both name and URL overrides internally
    except ValueError, IOError, OSError:
      result.status = HasBrokenDep
      let level = if getCurrentException() of PackageNotFoundError: Debug else: Warning
      message level, nimbleFile, "cannot resolve dependency package name:", name,
        "error:", getCurrentExceptionMsg()
      result.err.addError $nimbleFile, "cannot resolve package name: " & name
      url = toPkgUriRaw(parseUri("error://" & name))

    var err = false
    let query = parseVersionInterval(requirement, verIdx, err) # update err
    if err:
      if result.status != HasBrokenDep:
        warn nimbleFile, "broken nimble file: " & name
        result.status = HasBrokenNimbleFile
        result.err.addError $nimbleFile, "invalid 'requires' syntax in nimble file: " & req
    else:
      if cmpIgnoreCase(name, "nim") == 0 or cmpIgnoreCase($url, "https://github.com/nim-lang/Nim") == 0:
        let v = extractGeQuery(query)
        if v != Version"":
          result.nimVersion = v
      elif feature.len > 0:
        result.features.mgetOrPut(feature, @[]).add((url, query))
      else:
        result.requirements.add((url, query))
        for feature in reqsByFeatures:
          result.reqsByFeatures.mgetOrPut(url, initHashSet[string]()).incl(feature)

proc registerCommitOverride(nc: var NimbleContext; entry: string) =
  let (name, features, verIdx) = extractRequirementName(entry)
  let pin = entry[verIdx..^1].strip()
  if features.len > 0 or pin.len != 41 or pin[0] != '#' or
      not pin.substr(1).toLowerAscii().isLowerAlphaNum():
    raise newException(ValueError, "atlasOverrides requires a package and a full Git commit: " &
      entry)
  let url = nc.createUrl(name)
  let query = createQueryEq(Version(pin.toLowerAscii()))
  if url in nc.commitOverrides and nc.commitOverrides[url] != query:
    raise newException(ValueError, "conflicting atlasOverrides entries for " & $url)
  nc.commitOverrides[url] = query

proc parseNimbleFile*(nc: var NimbleContext; nimbleFile: Path;
                      readOverrides = false): NimbleRelease =
  let nimbleInfo = extractRequiresInfo(nimbleFile, readOverrides)
  # let nimbleHash = secureHashFile($nimbleFile)

  result = NimbleRelease(
    name: nimbleInfo.name,
    hasInstallHooks: nimbleInfo.hasInstallHooks,
    author: nimbleInfo.author,
    description: nimbleInfo.description,
    license: nimbleInfo.license,
    srcDir: nimbleInfo.srcDir,
    binDir: nimbleInfo.binDir,
    skipDirs: nimbleInfo.skipDirs,
    skipFiles: nimbleInfo.skipFiles,
    skipExt: nimbleInfo.skipExt,
    installDirs: nimbleInfo.installDirs,
    installFiles: nimbleInfo.installFiles,
    installExt: nimbleInfo.installExt,
    bin: nimbleInfo.bin,
    namedBin: nimbleInfo.namedBin,
    backend: nimbleInfo.backend,
    hasBin: nimbleInfo.hasBin,
    status: if nimbleInfo.hasErrors: HasBrokenNimbleFile else: Normal,
    # nimbleHash: nimbleHash,
    version: parseExplicitVersion(nimbleInfo.version)
  )

  for req in nimbleInfo.requires:
    processRequirement(nc, nimbleFile, req, "", result)
  
  for feature, reqs in nimbleInfo.features:
    discard result.features.mgetOrPut(feature, @[])
    for req in reqs:
      processRequirement(nc, nimbleFile, req, feature, result)

  if nimbleInfo.invalidAtlasOverrides:
    error nimbleFile, "atlasOverrides must be declared once as a constant list of strings"
    result.status = HasBrokenNimbleFile
  for entry in nimbleInfo.atlasOverrides:
    try:
      nc.registerCommitOverride(entry.strip())
    except ValueError, IOError, OSError:
      error nimbleFile, getCurrentExceptionMsg()
      result.status = HasBrokenNimbleFile

proc genRequiresLine(u: string): string =
  result = "requires \"$1\"\n" % u.escape("", "")

proc hasNimbleRequirement*(nimbleFile: Path; url: PkgUrl): bool =
  doAssert nimbleFile.string.fileExists()

  let names = [
    url.shortName().toLowerAscii(),
    url.projectName().toLowerAscii(),
    url.fullName().toLowerAscii(),
    url.requiresName().toLowerAscii()
  ]

  proc matchesRequirement(req: string): bool =
    let (name, _, _) = extractRequirementName(req)
    if name.toLowerAscii() in names:
      return true
    if name.isUrl():
      let reqUrl = createUrlSkipPatterns(name)
      if reqUrl.shortName().toLowerAscii() == url.shortName().toLowerAscii() or
          reqUrl.projectName().toLowerAscii() == url.projectName().toLowerAscii():
        return true

  let nimbleInfo = extractRequiresInfo(nimbleFile)
  for req in nimbleInfo.requires:
    if matchesRequirement(req):
      return true
  for _, reqs in nimbleInfo.features:
    for req in reqs:
      if matchesRequirement(req):
        return true

proc removeNimbleRequirement*(nimbleFile: Path; url: PkgUrl): bool =
  ## Removes a top-level, single-requirement line previously added by Atlas.
  ## Feature requirements and grouped requirements are left untouched.
  doAssert nimbleFile.string.fileExists()

  let names = [
    url.shortName().toLowerAscii(),
    url.projectName().toLowerAscii(),
    url.fullName().toLowerAscii(),
    url.requiresName().toLowerAscii()
  ]

  proc matchesRequirement(req: string): bool =
    let (name, _, _) = extractRequirementName(req)
    if name.toLowerAscii() in names:
      return true
    if name.isUrl():
      let reqUrl = createUrlSkipPatterns(name)
      return reqUrl.shortName().toLowerAscii() == url.shortName().toLowerAscii() or
        reqUrl.projectName().toLowerAscii() == url.projectName().toLowerAscii()

  let content = readFile($nimbleFile)
  var lines: seq[string]
  for line in content.splitLines():
    let stripped = line.strip()
    var remove = false
    if line == stripped and stripped.startsWith("requires "):
      let req = stripped["requires ".len .. ^1].strip()
      if req.len >= 2 and req[0] == '"' and req[^1] == '"':
        remove = matchesRequirement(req[1 .. ^2])
    if remove:
      result = true
    else:
      lines.add(line)

  if result:
    var updated = lines.join("\n")
    if content.len > 0 and content[^1] == '\n' and
        (updated.len == 0 or updated[^1] != '\n'):
      updated.add "\n"
    writeFile($nimbleFile, updated)

proc patchNimbleFile*(nc: var NimbleContext;
                      nimbleFile: Path, name: string) =
  var url = nc.createUrl(name)  # This will handle both name and URL overrides internally
  
  debug nimbleFile, "patching nimble file:", $nimbleFile, "to use package:", name, "url:", $url

  if url.isEmpty:
    error name, "cannot resolve package name: " & name
    return

  doAssert nimbleFile.string.fileExists()

  if hasNimbleRequirement(nimbleFile, url):
    info(nimbleFile, "nimble file up to date")
    return

  let name = url.requiresName()
  debug nimbleFile, "patching nimble file using:", $name

  let line = genRequiresLine(name)
  var f = open($nimbleFile, fmAppend)
  try:
    f.writeLine line
  finally:
    f.close()
  info(nimbleFile, "updated")
