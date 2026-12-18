# Package
version = "0.17.2"
author = "Araq"
description = "Atlas is a simple package cloner tool. It manages an isolated project."
license = "MIT"
srcDir = "src"
skipDirs = @["doc"]
binDir = "bin"
bin = @["atlas", "atlasrun"]
namedBin = {"atlasrun": "atlas-run"}.toTable

# Dependencies

requires "nim >= 2.0.0"
requires "sat#9d52513b3c68bfb929dbd687d4fb2836cfee6936"

task docs, "build Atlas's docs":
  exec "nim rst2html --putenv:atlasversion=$1 doc/atlas.md" % version
