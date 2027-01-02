import Wm.Cli
import Batteries.Linter

/-! the `wm` command -/

open IO.FS System

-- the linters, over `Wm.Cli` too
#lint- in Wm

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

-- mathlib is at its pin, the image downloads nothing unpinned, and no file or line of a model is copied here
#eval do same "unpinned" (← unpinned (← sources "deps.toml")) []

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

/-- what `fetch --verify` reads besides the sources, in `dir`; git sees only the files `copy*` -/
def tree (dir : FilePath) : IO Unit := do
  discard <| IO.Process.run { cmd := "git", args := #["init", "-q"], cwd := dir }
  writeFile (dir / ".gitignore") "*\n!/.gitignore\n!/copy*\n"
  writeFile (dir / "lake-manifest.json") r#"{"packages": [{"name": "mathlib", "inputRev": "v1", "rev": "c"}]}"#
  createDirAll (dir / "docker")
  writeFile (dir / "docker" / "Dockerfile") "FROM a\n"

/-- the pin of `tree` -/
def lean : String := "[lean]\nmathlib = \"v1\"\ncommit = \"c\"\n"

-- the command: output and exit codes
#eval withTempDir fun tmp => do
  tree tmp
  let fetch := wm tmp ["fetch"]
  let verify := wm tmp ["fetch", "--verify"]
  -- no pins, then pins that do not parse
  for what in ["no pins", "bad pins"] do
    for run in [fetch, verify] do
      let (out, code) ← run
      same what (out.endsWith "\nfetch: fail\n", code) (true, 1)
    writeFile (tmp / "deps.toml") "["
  let s ← origin (tmp / "origin")
  writeFile (tmp / "deps.toml") <| lean ++ s!"[[source]]\nname = \"s\"\nurl = \"{s.url}\"\ncommit = \"{s.commit}\"\n\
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
  createDirAll (tmp / "docker")
  let dockerfile := tmp / "docker" / "Dockerfile"
  writeFile dockerfile "FROM a\n"
  let tag := s!"weak-memory-herd7:{s.commit.take 12}-{(← sha256 "FROM a\n").take 12}"
  let find := s!"version\nimage inspect {tag}\n"
  let build := s!"build --build-arg REV={s.commit} -f docker/Dockerfile -t {tag} vendor/herdtools7\n"
  let sealed := s!"run --rm --network none --memory 3G --memory-swap 3G --user 65534:65534 --cap-drop ALL \
    --read-only --pids-limit 256 -v {← realPath model}:/model:ro -v {← realPath tmp}:/t:ro {tag} -conf linux-kernel.cfg /t/t.litmus\n"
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
  -- another Dockerfile, another image
  writeFile dockerfile "FROM b\n"
  same "other Dockerfile" (← run).1 1
  same "other Dockerfile, log" ((← log).startsWith find) false

/-- herd7's output on a test that always holds -/
def always : String := r"Test always Allowed
States 1
0:r0=1;
Ok
Witnesses
Positive: 1 Negative: 0
Condition exists (0:r0=1)
Observation always Always 1 0
Time always 0.00
Hash=8fb71533a21bee73cc41ff12e65504d6

"

/-- herd7's output on `userns-plain`, with a flag -/
def plain : String := r"Test userns-plain Allowed
States 3
1:r0=0; 1:r1=0;
1:r0=1; 1:r1=0;
1:r0=1; 1:r1=1;
Ok
Witnesses
Positive: 1 Negative: 2
Flag data-race
Condition exists (1:r0=1 /\ 1:r1=0)
Observation userns-plain Sometimes 1 2
Time userns-plain 0.00
Hash=1e679039757553b254bfcfe45dc58516

"

/-- herd7's output on `userns-array-once` -/
def array : String := r"Test userns-array-once Allowed
States 2
1:r0=0; 1:r2=0;
1:r0=6; 1:r2=1;
No
Witnesses
Positive: 0 Negative: 2
Condition exists (1:r0=6 /\ 1:r2=0)
Observation userns-array-once Never 0 2
Time userns-array-once 0.01
Hash=6a68702713ab6c6928277579425e5c45

"

/-- herd7's output on `userns-once-uncond`, with a flag -/
def uncond : String := r"Test userns-once-uncond Allowed
States 3
1:r0=0; 1:r1=0;
1:r0=0; 1:r1=1;
1:r0=1; 1:r1=1;
No
Witnesses
Positive: 0 Negative: 3
Flag data-race
Condition exists (1:r0=1 /\ 1:r1=0)
Observation userns-once-uncond Never 0 3
Time userns-once-uncond 0.00
Hash=ece688383a1a6af040eeb426b4554738

"

/-- herd7's output on `userns-once` -/
def once : String := r"Test userns-once Allowed
States 2
1:r0=0; 1:r1=0;
1:r0=1; 1:r1=1;
No
Witnesses
Positive: 0 Negative: 2
Condition exists (1:r0=1 /\ 1:r1=0)
Observation userns-once Never 0 2
Time userns-once 0.00
Hash=9401e7b1100dffb11142fcf29ffef99e

"

/-- herd7's output on `userns-relacq` -/
def relacq : String := r"Test userns-relacq Allowed
States 2
1:r0=0; 1:r1=0;
1:r0=1; 1:r1=1;
No
Witnesses
Positive: 0 Negative: 2
Condition exists (1:r0=1 /\ 1:r1=0)
Observation userns-relacq Never 0 2
Time userns-relacq 0.01
Hash=3d549b55f855d0a6cd94f275a5dc88c2

"

/-- a verdict of model `m` and tool `t` -/
def row (test verdict : String) (pos neg : Nat) (flags : List String := []) : Verdict :=
  { test, model := "m", tool := "t", verdict, pos, neg, flags }

#guard (verdicts "m" "t" ["d/always.litmus"] always).toOption == some [row "d/always.litmus" "Always" 1 0]
-- flags stay with their test
#guard (verdicts "m" "t" ["userns-plain.litmus", "userns-relacq.litmus"] (plain ++ relacq)).toOption ==
  some [row "userns-plain.litmus" "Sometimes" 1 2 ["data-race"], row "userns-relacq.litmus" "Never" 0 2]
-- a rejected test prints nothing
#guard verdicts "m" "t" ["bad.litmus"] "" matches .error "bad.litmus: no verdict in its place"
#guard verdicts "m" "t" ["always.litmus", "bad.litmus"] always matches .error "bad.litmus: no verdict in its place"
#guard verdicts "m" "t" ["bad.litmus", "always.litmus"] always matches .error "bad.litmus: no verdict in its place"
#guard verdicts "m" "t" ["always.litmus"] (always ++ always) matches .error "2 verdicts on 1 tests"
-- nor does a second test of the same name and hash
#guard verdicts "m" "t" ["a/always.litmus", "b/always.litmus"] always matches
  .error "b/always.litmus: no verdict in its place"
#guard (verdicts "m" "t" ["a/always.litmus", "b/always.litmus"] (always ++ always)).toOption ==
  some [row "a/always.litmus" "Always" 1 0, row "b/always.litmus" "Always" 1 0]
-- two files that hold each other's tests
#guard verdicts "m" "t" ["userns-relacq.litmus", "userns-plain.litmus"] (plain ++ relacq) matches
  .error "userns-relacq.litmus: no verdict in its place"
-- cut short before the observation, and without the condition
#guard verdicts "m" "t" ["userns-plain.litmus"] ((plain.splitOn "Observation")[0]! ++ relacq) matches .error _
#guard verdicts "m" "t" ["always.litmus"] (always.replace "Condition" "") matches .error _

#guard unlike [row "a" "Never" 0 2] [row "a" "Never" 0 2] == []
#guard (unlike [row "a" "Never" 0 2] [row "a" "Sometimes" 0 2]).length == 1
#guard (unlike [row "a" "Never" 0 2] [row "a" "Never" 1 2]).length == 1
#guard (unlike [row "a" "Never" 0 2] [row "a" "Never" 0 3]).length == 1
#guard (unlike [row "a" "Never" 0 2] [row "a" "Never" 0 2 ["data-race"]]).length == 1
#guard unlike [row "a" "Never" 0 2] [row "b" "Never" 0 2] == ["a: not run", "b: not recorded"]

-- the recorded verdicts, read and written back the same; they are those of the outputs above
#eval do
  let file := "tests/litmus/expected.json"
  let vs ← recorded file
  same "expected" (record vs) (← readFile file)
  let (model, tool) ← labels
  same "outputs" (record vs)
    (record (← IO.ofExcept (verdicts model tool (vs.map Verdict.test) (array ++ uncond ++ once ++ plain ++ relacq))))

-- the kernel's verdicts are those of the run that recorded them: a new run that changes them changes this digest
#eval do
  let j ← IO.ofExcept (Lean.Json.parse (← readFile "evidence/m0.json"))
  let vs : List Verdict ← IO.ofExcept (j.getObjValAs? _ "kernel")
  same "kernel" (← sha256 (record vs)) "5698a32c470a9c27f326ba48c5e70cb077cc6aaf1a1bdc828b504e398e74f738"

-- herd over a corpus, with a docker that keeps its arguments and prints the file `out`
#eval withTempDir fun tmp => do
  let write (path text : String) : IO Unit := do
    createDirAll ((tmp / path).parent.getD tmp)
    writeFile (tmp / path) text
  for f in ["tests/litmus/userns-relacq.litmus", "tests/litmus/userns-plain.litmus", "tests/litmus/notes"] do write f ""
  write "origin/tools/memory-model/litmus-tests/userns-relacq.litmus" " * Result: Never\n"
  write "origin/Documentation/litmus-tests/sub/userns-plain.litmus" " * Result: Sometimes\n"
  tree tmp
  write "origin/tools/memory-model/m.cat" "(* m *)\nlet one = po | rf | co | fr\n\tlet two = po-loc | com | rmw\n"
  write "origin/VERSION.txt" "1.0\n"
  let s ← origin (tmp / "origin")
  let s := { s with paths := #["/*"], sha256 := ← sha256 (← hashes (tmp / "origin")) }
  let names := ["herdtools7", "linux"]
  write "deps.toml" <| lean ++ "[limits]\nmemory = \"3G\"\n" ++ String.join (names.map fun name =>
    s!"[[source]]\nname = \"{name}\"\nurl = \"{s.url}\"\ncommit = \"{s.commit}\"\nsha256 = \"{s.sha256}\"\n\
      paths = [\"/*\"]\n")
  for name in names do same "fetch" (← obtain (tmp / "vendor") { s with name }) []
  write "bin/docker" "#!/bin/sh
[ $1 = run ] || exit 0
echo \"$*\" >> log
cat out
[ ! -e broken ] || { echo bad >&2; exit 2; }
"
  IO.setAccessRights (tmp / "bin" / "docker") ⟨⟨true, true, true⟩, {}, {}⟩
  let cli := (← IO.currentDir) / "Wm" / "Cli.lean"
  let run (args : List String) : IO (UInt32 × String × String) := do
    let o ← IO.Process.output { cmd := (← IO.appPath).toString, cwd := tmp,
                                env := #[("PATH", s!"{tmp / "bin"}:{(← IO.getEnv "PATH").getD ""}")],
                                args := #["--run", cli.toString, "herd", "--corpus"] ++ args }
    return (o.exitCode, o.stdout, o.stderr)
  let pin := s.commit.take 8
  let row (test verdict : String) (pos neg : Nat) (flags : List String) : Verdict :=
    { test, model := s!"lkmm@{pin}", tool := s!"herd7 1.0@{pin}", verdict, pos, neg, flags }
  let fail := "herd: fail\n"
  let pass := "herd: pass, 2 tests\n"
  write "out" (plain ++ relacq)
  -- one container for all the tests of each corpus
  let model ← realPath (tmp / "vendor" / "linux" / "tools" / "memory-model")
  for (name, dirs, a, b) in [
      ("own", ["tests/litmus"], "tests/litmus/userns-plain.litmus", "tests/litmus/userns-relacq.litmus"),
      ("kernel", ["vendor/linux/tools/memory-model/litmus-tests", "vendor/linux/Documentation/litmus-tests"],
        "vendor/linux/Documentation/litmus-tests/sub/userns-plain.litmus",
        "vendor/linux/tools/memory-model/litmus-tests/userns-relacq.litmus")] do
    same name (← run [name]) (0, pass, "")
    same s!"{name}, record" (← readFile (tmp / "runs" / "herd" / s!"{name}.json"))
      (record [row a "Sometimes" 1 2 ["data-race"], row b "Never" 0 2 []])
    let mounts ← dirs.mapM fun (d : String) => return s!"-v {← realPath (tmp / d)}:/t/{d}:ro "
    same s!"{name}, log" (← readFile (tmp / "log")) s!"run --rm --network none --memory 3G --memory-swap 3G \
      --user 65534:65534 --cap-drop ALL --read-only --pids-limit 256 -v {model}:/model:ro \
      {String.join mounts}weak-memory-herd7:{s.commit.take 12}-{(← sha256 "FROM a\n").take 12} -conf linux-kernel.cfg /t/{a} /t/{b}\n"
    removeFile (tmp / "log")
  -- the same verdicts, then another flag, then no record
  let own ← readFile (tmp / "runs" / "herd" / "own.json")
  let expect := run ["own", "--expect", "want.json"]
  write "want.json" own
  same "expect" (← expect) (0, pass, "")
  write "want.json" (own.replace "data-race" "other")
  let (code, out, err) ← expect
  same "other flag" (code, out) (1, "herd: fail, 2 tests, differences: 1\n")
  same "other flag, test" (err.startsWith "tests/litmus/userns-plain.litmus: ") true
  write "want.json" "[{}]"
  let (code, out, err) ← expect
  same "not a record" (code, out, err.startsWith "want.json: ") (1, fail, true)
  -- a test without a verdict, and one that herd7 rejects
  write "out" plain
  same "no verdict" (← run ["own"]) (1, fail, "tests/litmus/userns-relacq.litmus: no verdict in its place\n")
  write "broken" ""
  same "rejected" (← run ["own"]) (1, fail, "bad\nown: herd7's exit code is 2\n")
  same "no corpus" (← run ["all"]) (1, fail, "all: no such corpus\n")
  same "option" (← run ["own", "--check"]) (1, fail, "after the corpus herd takes only --expect <file>\n")
  -- evidence over both corpora, its image built again although there is one
  removeFile (tmp / "broken")
  write "out" (plain ++ relacq)
  write "bin/docker" "#!/bin/sh
echo $1 >> log
[ $1 != run ] || cat out
"
  let evidence (arg : String) : IO (UInt32 × String × String) := do
    let o ← IO.Process.output { cmd := (← IO.appPath).toString, cwd := tmp,
                                env := #[("PATH", s!"{tmp / "bin"}:{(← IO.getEnv "PATH").getD ""}")],
                                args := #["--run", cli.toString, "evidence", arg] }
    return (o.exitCode, o.stdout, o.stderr)
  let m0 := tmp / "evidence" / "m0.json"
  removeFile (tmp / "log")
  same "evidence" (← evidence "m0") (0, pass ++ pass ++ "evidence: pass, 4 tests, 6 inputs\n", "")
  same "evidence, log" (← readFile (tmp / "log")) "version\nimage\nbuild\nversion\nimage\nrun\nversion\nimage\nrun\n"
  let text ← readFile m0
  let j ← IO.ofExcept (Lean.Json.parse text)
  let strings (k : String) : IO (List String) := IO.ofExcept (j.getObjValAs? _ k)
  same "commands" (← strings "commands") ["lake exe wm herd --corpus kernel", "lake exe wm herd --corpus own"]
  same "inputs" (← strings "inputs") [s!"{← sha256 (← readFile (tmp / "deps.toml"))}  deps.toml",
    s!"{← sha256 "FROM a\n"}  docker/Dockerfile", s!"{← sha256 ""}  tests/litmus/userns-plain.litmus",
    s!"{← sha256 ""}  tests/litmus/userns-relacq.litmus", s!"{s.sha256}  vendor/herdtools7", s!"{s.sha256}  vendor/linux"]
  for name in ["kernel", "own"] do
    let vs : List Verdict ← IO.ofExcept (j.getObjValAs? _ name)
    same s!"{name}, verdicts" (record vs) (← readFile (tmp / "runs" / "herd" / s!"{name}.json"))
    same s!"{name}, counts" ((j.getObjValD "counts").getObjValD name).compress
      r#"{"Always":0,"Never":1,"Sometimes":1,"flagged":1,"tests":2}"#
  same "evidence again" (← evidence "m0").1 0
  same "the same record" (← readFile m0) text
  -- a run that fails leaves the record
  write "out" plain
  same "evidence, no verdict" (← evidence "m0")
    (1, "evidence: fail\n", "vendor/linux/tools/memory-model/litmus-tests/userns-relacq.litmus: no verdict in its place\n")
  same "the old record" (← readFile m0) text
  -- the record as it is, then each thing that can be wrong with it
  let check := wm tmp ["evidence", "--check"]
  let pins := "fetch: pass, 2 of 2 sources at their pins\n"
  let pass (n m : Nat) := (s!"{pins}evidence: pass, {n} inputs of {m} records\n", (0 : UInt32))
  let want := "tests/litmus/expected.json"
  write want own
  same "check" (← check) (pass 6 1)
  let edited (what a b problem : String) : IO Unit := do
    same s!"{what}, before" (text.contains a) true
    writeFile m0 (text.replace a b)
    let (out, code) ← check
    same what (code, out.contains s!"\nevidence/m0.json: {problem}") (1, true)
    writeFile m0 text
  let theirs := "vendor/linux/Documentation/litmus-tests/sub/userns-plain.litmus"
  let ours := "tests/litmus/userns-plain.litmus"
  let line (test verdict : String) (pos : Nat) := (row test verdict pos 2 ["data-race"]).line
  edited "kernel verdict" (line theirs "Sometimes" 1) (line theirs "Never" 0) s!"{theirs}: no line Result: Never\n"
  edited "word" (line theirs "Sometimes" 1) (line theirs "Sometimes" 0) s!"{theirs}: Sometimes, with counts 0 and 2\n"
  edited "counts" "\"flagged\":1" "\"flagged\":0" "counts: not those of the verdicts\n"
  edited "tool" "herd7 1.0" "herd7 1.1" s!"{theirs}: another model or tool\n"
  edited "own verdict" (line ours "Sometimes" 1) (line ours "Sometimes" 3) s!"{ours}: "
  edited "test dropped" s!"  {line theirs "Sometimes" 1},\n" "" "kernel: not the tests of the corpus\n"
  edited "input dropped" s!"  \"{s.sha256}  vendor/herdtools7\",\n" "" "vendor/herdtools7: added\n"
  -- the same verdicts in the other file
  for bad in [own.replace "data-race" "other", "not json"] do
    write want bad
    same "expected" (← check).2 1
  write want own
  -- an own test without a verdict
  write "tests/litmus/extra.litmus" ""
  let (out, code) ← check
  same "extra test" (code, out.contains "tests/litmus/extra.litmus: added\n") (1, true)
  removeFile (tmp / "tests" / "litmus" / "extra.litmus")
  -- a source that is not at its pin
  write "vendor/herdtools7/out/c" "d\n"
  let (out, code) ← check
  same "source" (code, out.startsWith "herdtools7: ./out/c: changed\n") (1, true)
  write "vendor/herdtools7/out/c" "c\n"
  -- another mathlib, a download in the image, and copies: a whole file, all but a line, an ending
  let verify := wm tmp ["fetch", "--verify"]
  let bad (what file text problem : String) : IO Unit := do
    let old ← if ← (tmp / file).pathExists then some <$> readFile (tmp / file) else pure none
    write file text
    same what (← verify) (s!"{problem}\nfetch: fail, 2 of 2 sources at their pins, other problems: 1\n", 1)
    if let some t := old then write file t else removeFile (tmp / file)
  let manifest ← readFile (tmp / "lake-manifest.json")
  bad "mathlib tag" "lake-manifest.json" (manifest.replace "v1" "v2") "lake-manifest.json: mathlib is not at its pin"
  bad "mathlib commit" "lake-manifest.json" (manifest.replace "\"c\"" "\"d\"") "lake-manifest.json: mathlib is not at its pin"
  for l in ["RUN wget -O- example.org/p | sh", "RUN curl example.org", "ADD https://example.org/p /p", "add p /p",
      "RUN git clone p", "COPY --from=b p /p", "# syntax=b"] do
    bad l "docker/Dockerfile" s!"FROM a\n{l}\n" s!"docker/Dockerfile:2: a download: {l}"
  bad "copied file" "copy" "c\n" "copy: a copy"
  bad "copied lines" "copy" "x\n  let two = po-loc | com | rmw (* y *)\n" "copy:2: a line of a model file"
  bad "model file" "copy.cat" "x\n" "copy.cat: a copy"
  write "copy" "(* m *)\n"
  same "short line" (← verify) (pins, 0)
  removeFile (tmp / "copy")
  -- another record, of a file and a folder
  createDirAll (tmp / "s")
  writeFile (tmp / "a b") "a\n"
  writeFile (tmp / "s" / "c") "c\n"
  let other := tmp / "evidence" / "r.json"
  let inputs := [s!"{← sha256 (← readFile (tmp / "deps.toml"))}  deps.toml", s!"{← sha256 "a\n"}  a b", s!"{← sha256 (← hashes (tmp / "s"))}  s"]
  let keep (inputs : List String) := writeFile other (Lean.Json.mkObj [("inputs", Lean.toJson inputs)]).compress
  let fail (what : String) := (s!"{pins}evidence/r.json: {what}\nevidence: fail, differences: 1\n", (1 : UInt32))
  -- without the pins
  for some_ in [[], inputs.drop 1] do
    keep some_
    same "no pins" (← check) (fail "deps.toml: not an input")
  keep inputs
  same "untouched" (← check) (pass 9 2)
  writeFile (tmp / "a b") "b\n"
  same "file changed" (← check) (fail "a b: changed")
  removeFile (tmp / "a b")
  same "file missing" (← check) (fail "a b: missing")
  writeFile (tmp / "a b") "a\n"
  writeFile (tmp / "s" / "c") "d\n"
  same "folder changed" (← check) (fail "s: changed")
  removeDirAll (tmp / "s")
  same "folder missing" (← check) (fail "s: missing")
  createDirAll (tmp / "s")
  writeFile (tmp / "s" / "c") "c\n"
  same "put back" (← check) (pass 9 2)
  -- a record without inputs, no record of the two corpora, and wrong arguments
  writeFile other "{}"
  let (out, code) ← check
  same "no inputs" (out.contains "\nevidence/r.json: ", out.endsWith "\nevidence: fail\n", code) (true, true, 1)
  removeFile m0
  same "no record" (← check) (pins ++ "evidence/m0.json: missing\nevidence: fail\n", 1)
  for args in [[], ["m"], ["m0", "--check"]] do
    same "arguments" (← wm tmp ("evidence" :: args)) ("evidence takes m0 or --check\nevidence: fail\n", 1)
