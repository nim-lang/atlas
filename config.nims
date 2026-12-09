import std/[os, strformat, strutils]

when defined(nimPreviewSlimSystem):
  import std/syncio

when defined(nimAtlasBootstrap):
  --path:"../dist/sat/src"
elif dirExists("../sat/src"):
  --path:"../sat/src"
elif dirExists("deps/sat/src"):
  --path:"deps/sat/src"
else:
  --path:"deps/sat"

--path:"$nim"
--nimcache:".nimcache"
--d:ssl
--d:useMalloc
--gc:atomicArc
--threads:on

task installSat, "install sat if needed":
  if not dirExists("../sat/src") and
      not dirExists("deps/sat/src") and
      not defined(nimAtlasBootstrap):
    exec "git clone https://github.com/nim-lang/sat deps/sat"

task build, "Build local atlas":
  installSatTask()
  if not dirExists("bin"):
    mkDir("bin")
  exec "nim c -d:debug -o:bin/atlas src/atlas.nim"
  exec "nim c -d:debug -o:bin/atlas-run src/atlasrun.nim"

task unitTests, "Runs unit tests":
  installSatTask()
  for kind, path in walkDir("tests/"):
    if kind == pcFile and path.endsWith(".nim"):
      let name = splitFile(path).name
      if not name.startsWith("t"): continue # run only t*.nim files
      echo fmt"[sigils] Running {path}"
      exec fmt"nim c -r {path}"

task tester, "Runs integration tests":
  installSatTask()
  exec "nim c -d:debug -r tests/run_tester.nim"

task buildRelease, "Build release":
  installSatTask()
  if not dirExists("bin"):
    mkDir("bin")
  when defined(macosx):
    let x86Args = "\"-target x86_64-apple-macos11 -arch x86_64 -DARCH=x86_64\""
    let x86CompileArgs = "--cpu:amd64 --passC:" & x86Args & " --passL:" & x86Args
    exec "nim c -d:release " & x86CompileArgs & " -o:./atlas_x86_64 src/atlas.nim"
    exec "nim c -d:release " & x86CompileArgs & " -o:./atlas-run_x86_64 src/atlasrun.nim"
    let armArgs = "\"-target arm64-apple-macos11 -arch arm64 -DARCH=arm64\""
    let armCompileArgs = "--cpu:arm64 --passC:" & armArgs & " --passL:" & armArgs
    exec "nim c -d:release " & armCompileArgs & " -o:./atlas_arm64 src/atlas.nim"
    exec "nim c -d:release " & armCompileArgs & " -o:./atlas-run_arm64 src/atlasrun.nim"
    exec "lipo -create -output bin/atlas atlas_x86_64 atlas_arm64"
    exec "lipo -create -output bin/atlas-run atlas-run_x86_64 atlas-run_arm64"
    rmFile("atlas_x86_64")
    rmFile("atlas_arm64")
    rmFile("atlas-run_x86_64")
    rmFile("atlas-run_arm64")
  else:
    let os = getEnv("OS")
    let arch = getEnv("ARCH")
    let cc = getEnv("CC")
    let ccArgs =
      if cc != "":
        " --gcc.exe:" & cc & " --gcc.linkerexe:" & cc
      else:
        ""
    if os != "" and arch != "":
      if os == "windows":
        exec "nim c -d:release -d:mingw -o:bin/atlas src/atlas.nim"
        exec "nim c -d:release -d:mingw -o:bin/atlas-run src/atlasrun.nim"
      else:
        exec "nim c -d:release --cpu:" & arch & " --os:" & os & ccArgs & " -o:bin/atlas src/atlas.nim"
        exec "nim c -d:release --cpu:" & arch & " --os:" & os & ccArgs & " -o:bin/atlas-run src/atlasrun.nim"
    else:
      exec "nim c -d:release -o:bin/atlas src/atlas.nim"
      exec "nim c -d:release -o:bin/atlas-run src/atlasrun.nim"

task installNimbleDir, "Build and install atlas to $HOME/.nimble/bin":
  buildReleaseTask()
  let nimbleBin = getHomeDir() / ".nimble" / "bin"
  let installedAtlas = nimbleBin / "atlas"
  let installedAtlasRun = nimbleBin / "atlas-run"
  if not dirExists(nimbleBin):
    mkDir(nimbleBin)
  if fileExists(installedAtlas):
    rmFile(installedAtlas)
  if fileExists(installedAtlasRun):
    rmFile(installedAtlasRun)
  cpFile("bin" / "atlas", installedAtlas)
  cpFile("bin" / "atlas-run", installedAtlasRun)
  echo "Installed Atlas to " & nimbleBin
  exec nimbleBin / "atlas" & " -v "

task cleanTests, "Clean tests":
  echo "Stashing any changes to tests"
  exec "git stash -- tests"
  echo "Removing tests"
  rmDir("tests")
  echo "Checking out tests for a clean slate"
  exec "git checkout -- tests"

task testReposSetup, "Setup atlas-tests from a cached zip":
  let version = "0.1.5"
  let repo = "https://github.com/nim-lang/atlas-tests"
  const file = "atlas-tests.zip"
  let url = fmt"{repo}/releases/download/v{version}/{file}"
  let hasTestRepos = dirExists("atlas-tests")
  var actualver = ""
  if hasTestRepos:
    actualver =
      if fileExists("atlas-tests/atlas_tests.nimble"):
        readFile("atlas-tests/atlas_tests.nimble").split("=")[^1].replace("\"","").strip()
      else:
        "0.0.0"
    echo "Atlas Tests: got version: ", actualver , " expected: ", version
    if version in actualver:
      return
    echo "Atlas Tests Outdated; Updating..."
  else:
    cleanTestsTask()

  echo "Downloading Test Repos zip"
  exec(fmt"curl --fail --location --retry 3 -o {file} {url}")
  if hasTestRepos:
    echo "Moving old Test Repos aside"
    mvDir("atlas-tests", "atlas-tests-old-" & actualver)
  echo "Unzipping Test Repos"
  when defined(windows):
    # Windows PowerShell can inherit PowerShell 7's incompatible archive module.
    exec "powershell -NoProfile -NonInteractive -Command \"" &
      "$ErrorActionPreference = 'Stop'; " &
      "Add-Type -AssemblyName System.IO.Compression.FileSystem; " &
      "[System.IO.Compression.ZipFile]::ExtractToDirectory('" & file & "', '.')\""
  else:
    exec(fmt"unzip -o {file}")

task runGitHttpServer, "Run test http server":
  testReposSetupTask()
  exec "nim c -r tests/githttpserver.nim atlas-tests/ws_integration atlas-tests/ws_generated"

task test, "Runs all tests":
  testReposSetupTask() # download atlas-tests
  unitTestsTask() # tester runs both
  testerTask()

task docs, "build Atlas's docs":
  exec "nim rst2html --putenv:atlasversion=$1 --d:nimPreviewSlimSystem doc/atlas.md" % version
