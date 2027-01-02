import Wm.Cli

/-! the `wm` command -/

open IO.FS System

/-- one `sha256sum` line, its digest all `c` -/
def line (c : Char) (path : String) : String := "".pushn c 64 ++ "  " ++ path ++ "\n"

#guard differ "" "" == []
#guard differ (line 'a' "./x" ++ line 'b' "./y z") (line 'a' "./x" ++ line 'b' "./y z") == []
#guard differ (line 'a' "./x" ++ line 'b' "./y  z") (line 'a' "./x" ++ line 'c' "./y  z") == ["./y  z: changed"]
#guard differ (line 'a' "./x" ++ line 'b' "./y") (line 'b' "./y" ++ line 'a' "./z") == ["./x: missing", "./z: added"]

/-- fails unless the two are equal -/
def same {α : Type} [BEq α] [ToString α] (what : String) (got want : α) : IO Unit :=
  unless got == want do throw <| .userError s!"{what}: {got}, not {want}"

/-- makes `at_` a link to `to` -/
def link (to : String) (at_ : FilePath) : IO Unit :=
  discard <| IO.Process.run { cmd := "ln", args := #["-sfn", to, at_.toString] }

/-- the `sha256sum` lines of the source of `origin` -/
def text : String :=
  "87428fc522803d31065e7bce3cf03fe475096631e5e07bbd7a0fde60c4cf25c7  ./in/a\n\
   0263829989b6fd954f72baaf2fc64bc2e2f01d692d4de72986ea808f6e99813f  ./in/b\n"

/-- a repository in `dir`, and the source that pins its `in` -/
def origin (dir : FilePath) : IO Source := do
  let git args := IO.Process.run { cmd := "git", args, cwd := dir }
  createDirAll (dir / "in")
  createDirAll (dir / "out")
  writeFile (dir / "in" / "a") "a\n"
  writeFile (dir / "in" / "b") "b\n"
  writeFile (dir / "out" / "c") "c\n"
  link "a" (dir / "in" / "l")
  link "c" (dir / "out" / "l")
  discard <| git #["init", "-q"]
  discard <| git #["add", "."]
  discard <| git #["-c", "user.name=t", "-c", "user.email=t", "-c", "commit.gpgsign=false", "commit", "-qm", "t"]
  return { name := "s", url := (← realPath dir).toString, commit := (← git #["rev-parse", "HEAD"]).trimAscii.toString,
           sha256 := ← sha256 text, paths := #["/in/"] }

-- the pins parse
#eval do
  same "sources" ((← sources "deps.toml").toList.map Source.name)
    ["linux", "linux-mainline", "herdtools7", "rust", "litmus", "litmus-riscv"]

-- a source, fetched and then tampered with
#eval withTempDir fun tmp => do
  let s ← origin (tmp / "origin")
  let vendor := tmp / "vendor"
  let dir := vendor / "s"
  let verify := problems vendor s
  same "before" (← verify) ["not fetched"]
  same "fetch" (← obtain vendor s) []
  same "verify" (← verify) []
  same "lines" (← readFile (vendor / "s.sha256")) text
  let digest (t : String) := return s!"digest {← sha256 t}, not {s.sha256}"
  -- a changed, an added and a removed file
  writeFile (dir / "in" / "a") "b\n"
  same "changed" (← verify) ["./in/a: changed", ← digest (← hashes dir)]
  writeFile (dir / "in" / "a") "a\n"
  writeFile (dir / "d") ""
  same "added" (← verify) ["./d: added", ← digest (← hashes dir)]
  removeFile (dir / "d")
  removeFile (dir / "in" / "b")
  same "removed" (← verify) ["./in/b: missing", ← digest (← hashes dir)]
  -- fetch repairs it
  same "again" (← obtain vendor s) []
  -- links, which the digest does not cover, staged or not
  let stage := discard <| IO.Process.run { cmd := "git", args := #["add", "-A", "in"], cwd := dir }
  link "b" (dir / "in" / "l")
  same "link changed" (← verify) ["./in/l: changed"]
  stage
  same "link changed, staged" (← verify) ["./in/l: changed"]
  removeFile (dir / "in" / "l")
  same "link removed" (← verify) ["./in/l: missing"]
  stage
  same "link removed, staged" (← verify) ["./in/l: missing"]
  link "a" (dir / "in" / "l")
  link "a" (dir / "in" / "m")
  same "link added" (← verify) ["./in/m: added"]
  stage
  same "link added, staged" (← verify) ["./in/m: added"]
  -- fetch repairs a link
  same "links again" (← obtain vendor s) []
  same "no link" (← (dir / "in" / "m").pathExists) false
  -- a pin that moved
  let zero := "".pushn '0' 40
  same "commit" (← problems vendor { s with commit := zero }) [s!"commit {s.commit}, not {zero}"]
  same "digest" (← obtain vendor { s with sha256 := zero }) [s!"digest {s.sha256}, not {zero}"]
  -- the right files need no origin, whatever the kept lines
  removeDirAll (tmp / "origin")
  same "offline" (← obtain vendor s) []
  writeFile (vendor / "s.sha256") (text ++ line 'a' "./e")
  same "lines edited" (← verify) ["./e: missing"]
  same "lines edited, offline" (← obtain vendor s) []
  removeFile (vendor / "s.sha256")
  same "no lines" (← verify) ["s.sha256: missing"]
  same "no lines, offline" (← obtain vendor s) []
  same "lines again" (← readFile (vendor / "s.sha256")) text
  -- a failed fetch leaves the old checkout
  if let .ok _ ← (obtain vendor { s with commit := zero }).toBaseIO then throw <| IO.userError "no origin: no error"
  same "old checkout" (← verify) []

/-- runs `wm` in `dir`: its output and its exit code -/
def wm (dir : FilePath) (args : List String) : IO (String × UInt32) := do
  let home ← IO.currentDir
  IO.Process.setCurrentDir dir
  try withIsolatedStreams (main args) finally IO.Process.setCurrentDir home

-- the command: output and exit codes
#eval withTempDir fun tmp => do
  let fetch := wm tmp ["fetch"]
  let verify := wm tmp ["fetch", "--verify"]
  -- no pins, then pins that do not parse
  for what in ["no pins", "bad pins"] do
    for run in [fetch, verify] do
      let (out, code) ← run
      same what (out.endsWith "\nfetch: fail\n", code) (true, 1)
    writeFile (tmp / "deps.toml") "["
  let s ← origin (tmp / "origin")
  writeFile (tmp / "deps.toml") s!"[[source]]\nname = \"s\"\nurl = \"{s.url}\"\ncommit = \"{s.commit}\"\n\
    sha256 = \"{s.sha256}\"\npaths = [\"/in/\"]\n"
  let fail := "fetch: fail, 0 of 1 sources at their pins\n"
  let pass := "fetch: pass, 1 of 1 sources at their pins\n"
  -- verify only checks
  same "verify, not fetched" (← verify) ("s: not fetched\n" ++ fail, 1)
  same "vendor" (← (tmp / "vendor").pathExists) false
  same "fetch" (← fetch) (pass, 0)
  same "verify" (← verify) (pass, 0)
  let a := tmp / "vendor" / "s" / "in" / "a"
  writeFile a "b\n"
  let now ← sha256 (← hashes (tmp / "vendor" / "s"))
  same "verify, changed" (← verify) (s!"s: ./in/a: changed\ns: digest {now}, not {s.sha256}\n" ++ fail, 1)
  same "left alone" (← readFile a) "b\n"
  same "fetch, changed" (← fetch) (pass, 0)
  same "repaired" (← readFile a) "a\n"
  same "option" (← wm tmp ["fetch", "--check"]) ("fetch: fail, the only option is --verify\n", 1)

-- herd with a docker that keeps its arguments, each run in its own process for its PATH
#eval withTempDir fun tmp => do
  same "no file" (← wm tmp ["herd"]) ("herd takes one litmus test\nherd: fail\n", 1)
  same "no test" (← wm tmp ["herd", "t.litmus"]) ("t.litmus: no such test\nherd: fail\n", 1)
  same "a folder" (← wm tmp ["herd", "."]) (".: no such test\nherd: fail\n", 1)
  writeFile (tmp / "t.litmus") ""
  let cli := (← IO.currentDir) / "Wm" / "Cli.lean"
  let run (path : String) : IO (UInt32 × String × String) := do
    let o ← IO.Process.output { cmd := (← IO.appPath).toString, cwd := tmp, env := #[("PATH", path)],
                                args := #["--run", cli.toString, "herd", "t.litmus"] }
    return (o.exitCode, o.stdout, o.stderr)
  let bin := tmp / "bin"
  createDirAll bin
  let fail := "herd: fail\n"
  same "no docker" (← run bin.toString) (1, fail, "docker is not installed or not running\n")
  writeFile (bin / "docker") "#!/bin/sh
echo \"$*\" >> log
case $1 in
  image) [ -e built ] ;;
  build) [ ! -e broken ] && touch built ;;
  run) echo states; [ ! -e broken ] ;;
esac
"
  IO.setAccessRights (bin / "docker") ⟨⟨true, true, true⟩, {}, {}⟩
  let run := run s!"{bin}:{(← IO.getEnv "PATH").getD ""}"
  let log : IO String := do
    let l ← readFile (tmp / "log")
    removeFile (tmp / "log")
    return l
  let s ← origin (tmp / "origin")
  let pins : List Source := ["herdtools7", "linux"].map ({ s with name := · })
  writeFile (tmp / "deps.toml") <| "[limits]\nmemory = \"3G\"\n" ++ String.join (pins.map fun (s : Source) =>
    s!"[[source]]\nname = \"{s.name}\"\nurl = \"{s.url}\"\ncommit = \"{s.commit}\"\nsha256 = \"{s.sha256}\"\n\
      paths = [\"/in/\"]\n")
  same "no image source" (← run) (1, fail, "herdtools7: not fetched\n")
  for s in pins do same "fetch" (← obtain (tmp / "vendor") s) []
  let model := tmp / "vendor" / "linux" / "tools" / "memory-model"
  createDirAll model
  let tag := s!"weak-memory-herd7:{s.commit.take 12}"
  let find := s!"version\nimage inspect {tag}\n"
  let build := s!"build --build-arg REV={s.commit} -f docker/Dockerfile -t {tag} vendor/herdtools7\n"
  let sealed := s!"run --rm --network none --memory 3G --cap-drop ALL --read-only --pids-limit 256 \
    -v {← realPath model}:/model:ro -v {← realPath tmp}:/t:ro {tag} -conf linux-kernel.cfg /t/t.litmus\n"
  discard log
  writeFile (tmp / "broken") ""
  same "broken build" (← run) (1, fail, s!"{tag}: the build failed\n")
  same "broken build, log" (← log) (find ++ build)
  removeFile (tmp / "broken")
  same "first run" (← run) (0, "states\nherd: pass, 1 test\n", "")
  same "first run, log" (← log) (find ++ build ++ sealed)
  writeFile (tmp / "broken") ""
  same "rejected" (← run) (1, "states\n" ++ fail, "t.litmus: herd7's exit code is 1\n")
  same "rejected, log" (← log) (find ++ sealed)
