import Lake.Toml.Decode
import Lake.Toml.Load

open Lake Toml System

/-- one `[[source]]` of `deps.toml` -/
structure Source where
  /-- its folder in `vendor/` -/
  name : String
  /-- its git repository -/
  url : String
  /-- the full id of its commit -/
  commit : String
  /-- the digest of its `sha256sum` lines -/
  sha256 : String
  /-- its sparse checkout patterns -/
  paths : Array String

instance : DecodeToml Source where
  decode v := do
    let t ← v.decodeTable
    return { name := ← t.decode `name, url := ← t.decode `url, commit := ← t.decode `commit,
             sha256 := ← t.decode `sha256, paths := ← t.decode `paths }

/-- what `f` decodes from a TOML file -/
def load {α : Type} (path : FilePath) (f : Table → EDecodeM α) : IO α := do
  let text ← IO.FS.readFile path
  match ← (loadToml (Lean.Parser.mkInputContext text path.toString)).toBaseIO with
  | .error log => throw <| .userError <| "\n".intercalate (← log.toList.mapM fun m => m.toString)
  | .ok t =>
    match f t #[] with
    | .ok a _ => return a
    | .error _ es => throw <| .userError s!"{path}: {"\n".intercalate (es.toList.map (·.msg))}"

/-- every source of a `deps.toml` -/
def sources (path : FilePath) : IO (Array Source) := load path (·.decode `source)

/-- the SHA-256 of a text -/
def sha256 (text : String) : IO String :=
  return ((← IO.Process.run { cmd := "sha256sum" } text).take 64).toString

/-- the `sha256sum` lines of a checkout, in byte order of the paths -/
def hashes (dir : FilePath) : IO String :=
  IO.Process.run { cmd := "bash", cwd := dir, args := #["-c", "set -o pipefail; \
    find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum"] }

/-- the links of a checkout as lines of blob id and path; the digest covers only files -/
def links (dir : FilePath) : IO String :=
  IO.Process.run { cmd := "bash", cwd := dir, args := #["-c", "set -o pipefail; \
    find . -path ./.git -prune -o -type l -print0 | while IFS= read -rd '' p; do \
    echo \"$(readlink -n \"$p\" | git hash-object --stdin)  $p\"; done"] }

/-- the links that the pinned commit has under the paths of a source, as the same lines -/
def pinnedLinks (dir : FilePath) (s : Source) : IO String :=
  IO.Process.run { cmd := "bash", cwd := dir, args := #["-c", "set -o pipefail; \
    git ls-tree -rz \"$0\" | sed -zn 's/^120000 [^\\t]*\\t//p' | \
    git sparse-checkout check-rules -z --no-cone --rules-file <(printf '%s\\n' \"$@\") | \
    while IFS= read -rd '' p; do echo \"$(git rev-parse \"$0:$p\")  ./$p\"; done", s.commit] ++ s.paths }

/-- the paths on which two lists of digest and path differ -/
def differ (kept now : String) : List String :=
  let rows (s : String) := ((s.splitOn "\n").filter (· ≠ "")).map fun l =>
    let h := (l.takeWhile (· ≠ ' ')).toString
    ((l.drop (h.length + 2)).toString, h)
  let old := Std.HashMap.ofList (rows kept)
  let new := Std.HashMap.ofList (rows now)
  (rows kept).filterMap (fun (p, h) => match new[p]? with
    | none => some s!"{p}: missing"
    | some g => if g == h then none else some s!"{p}: changed") ++
  (rows now).filterMap fun (p, _) => if old.contains p then none else some s!"{p}: added"

/-- how the checkout of a source differs from its pin; offline -/
def problems (vendor : FilePath) (s : Source) : IO (List String) := do
  let dir := vendor / s.name
  let kept := vendor / s!"{s.name}.sha256"
  unless ← dir.isDir do return ["not fetched"]
  let head := (← IO.Process.output { cmd := "git", args := #["rev-parse", "HEAD"], cwd := dir }).stdout.trimAscii.toString
  unless head == s.commit do return [s!"commit {head}, not {s.commit}"]
  let now ← hashes dir
  let digest ← sha256 now
  let paths ← if ← kept.pathExists then pure (differ (← IO.FS.readFile kept) now)
    else pure [s!"{s.name}.sha256: missing"]
  return paths ++ differ (← pinnedLinks dir s) (← links dir) ++
    if digest == s.sha256 then [] else [s!"digest {digest}, not {s.sha256}"]

/-- checks a source out afresh, in place of the old checkout, and keeps its `sha256sum` lines -/
def checkout (vendor : FilePath) (s : Source) : IO Unit := do
  let dir := vendor / s.name
  let new := vendor / s!"{s.name}.new"
  if ← new.pathExists then IO.FS.removeDirAll new
  IO.FS.createDirAll new
  let git (args : Array String) (input : String := "") :=
    discard <| IO.Process.run { cmd := "git", args, cwd := new } input
  git #["init"]
  git #["remote", "add", "origin", s.url]
  git #["config", "core.autocrlf", "false"]
  git #["sparse-checkout", "set", "--no-cone", "--stdin"] ("\n".intercalate s.paths.toList ++ "\n")
  git #["fetch", "--depth", "1", "--filter=blob:none", "origin", s.commit]
  git #["checkout", "--detach", s.commit]
  if ← dir.pathExists then IO.FS.removeDirAll dir
  IO.FS.rename new dir
  IO.FS.writeFile (vendor / s!"{s.name}.sha256") (← hashes dir)

/-- fetches a source unless it is already at its pin; what is still wrong after that -/
def obtain (vendor : FilePath) (s : Source) : IO (List String) := do
  let dir := vendor / s.name
  -- right files, lines kept again
  if ← dir.isDir then
    let now ← hashes dir
    if (← sha256 now) == s.sha256 then IO.FS.writeFile (vendor / s!"{s.name}.sha256") now
  if (← problems vendor s).isEmpty then return []
  checkout vendor s
  problems vendor s

/-- the files of this repository that are a pinned file or a model file, or hold a line of a model file;
only lines of 20 characters or more, since a short one can be anybody's -/
def copies (all : Array Source) : IO (List String) := do
  let out ← IO.Process.run { cmd := "git", args := #["ls-files", "-coz", "--exclude-standard"] }
  let files ← (out.splitOn "\x00").filterM fun (f : String) => return f ≠ "" && (← FilePath.pathExists f)
  let rows (s : String) := (s.splitOn "\n").filter (· ≠ "")
  let pinned ← all.toList.flatMapM fun s => return rows (← IO.FS.readFile s!"vendor/{s.name}.sha256")
  let known := Std.HashSet.ofList (pinned.map fun l => (l.take 64).toString)
  let sums ← IO.Process.run { cmd := "sha256sum", args := files.toArray }
  let whole := (rows sums).filter fun l => known.contains (l.take 64).toString ||
    [".cat", ".bell", ".def", ".cfg"].any fun e => l.endsWith e
  let o ← IO.Process.output { cmd := "bash", env := #[("LC_ALL", "C")], args := #["-c", "grep -anHFf <( \
    find vendor/ -type f -regex '.*[.]\\(cat\\|bell\\|def\\|cfg\\)' -exec cat {} + | \
    sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -E '.{20}') -- \"$@\"", "grep"] ++ files }
  -- 1 is no line
  unless o.exitCode ≤ 1 do throw <| .userError s!"grep: {o.stderr}"
  return whole.map (fun l => s!"{l.drop 66}: a copy") ++
    (rows o.stdout).map fun l => s!"{":".intercalate ((l.splitOn ":").take 2)}: a line of a model file"

/-- what is not at a pin besides the sources: Mathlib in the manifest, a download in `docker/`, a copied file -/
def unpinned (all : Array Source) : IO (List String) := do
  let pin (k : Lean.Name) : IO String := load "deps.toml" fun t => do (← t.decode `lean : Table).decode k
  let j ← IO.ofExcept (Lean.Json.parse (← IO.FS.readFile "lake-manifest.json"))
  let ps : List Lean.Json ← IO.ofExcept (j.getObjValAs? _ "packages")
  let pinned := [("name", "mathlib"), ("inputRev", ← pin `mathlib), ("rev", ← pin `commit)]
  let mathlib := if ps.any fun p => pinned.all fun (k, v) => p.getObjValD k == .str v then []
    else ["lake-manifest.json: mathlib is not at its pin"]
  let downloads ← (← FilePath.readDir "docker").toList.flatMapM fun f => do
    let bad (l : String) := l.trimAsciiStart.startsWith "add" ||
      ["://", "curl", "wget", "git", "--from", "syntax="].any fun w => l.contains w
    return ((← IO.FS.lines f.path).toList.zipIdx.filter fun (l, _) => bad l.toLower).map fun (l, i) =>
      s!"{f.path}:{i + 1}: a download: {l}"
  return mathlib ++ downloads ++ (← copies all)

/-- `wm fetch`: every source into `vendor/` at its pin; `--verify` only checks, and the other pins too -/
def fetch (args : List String) : IO UInt32 := do
  unless args.isEmpty || args == ["--verify"] do
    IO.eprintln "fetch: fail, the only option is --verify"
    return 1
  let all ← sources "deps.toml"
  let runs ← all.mapM fun s => IO.asTask (if args.isEmpty then obtain "vendor" s else problems "vendor" s)
  let mut bad := 0
  for (s, r) in all.zip runs do
    let ps := match r.get with
      | .ok ps => ps
      | .error e => [toString e]
    for p in ps do IO.eprintln s!"{s.name}: {p}"
    unless ps.isEmpty do bad := bad + 1
  let rest ← if bad == 0 && !args.isEmpty then unpinned all else pure []
  for p in rest do IO.eprintln p
  let ok := bad == 0 && rest.isEmpty
  IO.println <| s!"fetch: {if ok then "pass" else "fail"}, {all.size - bad} of {all.size} sources at their pins" ++
    if rest.isEmpty then "" else s!", other problems: {rest.length}"
  return if ok then 0 else 1

/-- runs docker: its exit code -/
def docker (args : Array String) (out : IO.Process.Stdio := .inherit) : IO UInt32 := do
  (← IO.Process.spawn { cmd := "docker", args, stdin := .null, stdout := out, stderr := out }).wait

/-- herd7's recorded verdict on one litmus test -/
structure Verdict where
  /-- the path of the test -/
  test : String
  /-- the model and its commit -/
  model : String
  /-- herd7's version and commit -/
  tool : String
  /-- `Always`, `Sometimes` or `Never` -/
  verdict : String
  /-- how many executions meet the condition -/
  pos : Nat
  /-- how many do not -/
  neg : Nat
  /-- the flags the model raised -/
  flags : List String
deriving BEq, Lean.ToJson, Lean.FromJson

/-- a verdict as one line of JSON -/
def Verdict.line (v : Verdict) : String :=
  let j := Lean.toJson v
  let fields := ["test", "model", "tool", "verdict", "pos", "neg", "flags"].map fun k =>
    s!"\"{k}\": {(j.getObjValD k).compress}"
  "{" ++ ", ".intercalate fields ++ "}"

/-- the text of a file of verdicts -/
def record (vs : List Verdict) : String := "[\n  " ++ ",\n  ".intercalate (vs.map (·.line)) ++ "\n]\n"

/-- the verdicts in a file -/
def recorded (file : String) : IO (List Verdict) := do
  match Lean.Json.parse (← IO.FS.readFile file) >>= Lean.fromJson? with
  | .ok vs => return vs
  | .error e => throw <| .userError s!"{file}: {e}"

/-- the verdicts in herd7's output on `tests`; an error unless each has exactly one. herd7 takes the tests in
their order and drops one of the same name and hash without a word, so a verdict counts only in its place -/
def verdicts (model tool : String) (tests : List String) (out : String) : Except String (List Verdict) := do
  let mut all : List Verdict := []
  let mut test := ""
  let mut flags := []
  let mut cond := false
  for l in out.splitOn "\n" do
    match l.splitOn " " with
    | "Test" :: t :: _ => test := t; flags := []; cond := false
    | "Flag" :: f => flags := flags ++ [" ".intercalate f]
    | "Condition" :: _ => cond := true
    | ["Observation", t, verdict, p, n] =>
      if let (true, some pos, some neg) := (t == test && cond, p.toNat?, n.toNat?) then
        all := { test, model, tool, verdict, pos, neg, flags } :: all
    | _ => pure ()
  let got := all.reverse
  for (f, i) in tests.zipIdx do
    unless got[i]?.map (·.test) == FilePath.fileStem f do throw s!"{f}: no verdict in its place"
  unless got.length == tests.length do throw s!"{got.length} verdicts on {tests.length} tests"
  return (tests.zip got).map fun (f, v) => { v with test := f }

/-- how the verdicts of a run differ from the recorded ones -/
def unlike (want got : List Verdict) : List String :=
  want.filterMap (fun w => match got.find? (·.test == w.test) with
    | none => some s!"{w.test}: not run"
    | some g => if g == w then none else some s!"{w.test}: {g.line}, not {w.line}") ++
  got.filterMap fun g => if want.any (·.test == g.test) then none else some s!"{g.test}: not recorded"

/-- docker's arguments for herd7, up to the tests, with each folder of `mounts` at its place; the image is
built if this Dockerfile has none, and in any case if `fresh` -/
def sealed (mounts : List (String × String)) (fresh : Bool := false) : IO (Array String) := do
  let fail {α : Type} (why : String) : IO α := throw <| .userError why
  unless (← (docker #["version"] .null).toBaseIO) matches .ok 0 do fail "docker is not installed or not running"
  let all ← sources "deps.toml"
  let source (name : String) : IO Source := do
    let some s := all.find? (·.name == name) | fail s!"{name}: not in deps.toml"
    let ps ← problems "vendor" s
    unless ps.isEmpty do fail <| "\n".intercalate <| ps.map (s!"{name}: {·}")
    return s
  let commit := (← source "herdtools7").commit
  discard <| source "linux"
  let memory : String ← load "deps.toml" fun t => do (← t.decode `limits : Table).decode `memory
  let tag := s!"weak-memory-herd7:{commit.take 12}-{(← sha256 (← IO.FS.readFile "docker/Dockerfile")).take 12}"
  unless (← docker #["image", "inspect", tag] .null) == 0 && !fresh do
    unless (← docker #["build", "--build-arg", s!"REV={commit}", "-f", "docker/Dockerfile", "-t", tag,
        "vendor/herdtools7"]) == 0 do fail s!"{tag}: the build failed"
  -- no swap on top of the cap
  let mut args := #["run", "--rm", "--network", "none", "--memory", memory, "--memory-swap", memory,
    "--user", "65534:65534", "--cap-drop", "ALL", "--read-only", "--pids-limit", "256"]
  for (dir, place) in ("vendor/linux/tools/memory-model", "/model") :: mounts do
    args := args ++ #["-v", s!"{← IO.FS.realPath dir}:{place}:ro"]
  return args ++ #[tag, "-conf", "linux-kernel.cfg"]

/-- the model and the tool of a verdict, as `deps.toml` pins them -/
def labels : IO (String × String) := do
  let all ← sources "deps.toml"
  let pin (name : String) := ((all.find? (·.name == name)).map (·.commit)).getD "" |>.take 8
  let version := (← IO.FS.readFile "vendor/herdtools7/VERSION.txt").trimAscii
  return (s!"lkmm@{pin "linux"}", s!"herd7 {version}@{pin "herdtools7"}")

/-- the folders of each corpus -/
def corpora : List (String × List String) :=
  [("own", ["tests/litmus"]),
   ("kernel", ["vendor/linux/tools/memory-model/litmus-tests", "vendor/linux/Documentation/litmus-tests"])]

/-- the litmus tests under some folders, in order -/
def litmus (dirs : List String) : IO (List String) := do
  let files ← dirs.flatMapM fun (d : String) => return (← FilePath.walkDir d).toList.filter (·.extension == some "litmus")
  return (files.map toString).mergeSort

/-- herd7's verdict on every test of a corpus, all from one container -/
def corpus (name : String) : IO (List Verdict) := do
  let some dirs := corpora.lookup name | throw <| .userError s!"{name}: no such corpus"
  let args ← sealed (dirs.map fun (d : String) => (d, s!"/t/{d}"))
  let tests ← litmus dirs
  let o ← IO.Process.output { cmd := "docker", args := args ++ tests.map ("/t/" ++ ·) }
  IO.eprint o.stderr
  unless o.exitCode == 0 do throw <| .userError s!"{name}: herd7's exit code is {o.exitCode}"
  let (model, tool) ← labels
  IO.ofExcept <| verdicts model tool tests o.stdout

/-- `wm herd <file>`: herd7's own output on one litmus test. `wm herd --corpus <name>`: its verdicts into
`runs/herd/`; `--expect <file>` after that compares them with the recorded ones -/
def herd (args : List String) : IO UInt32 := do
  let fail {α : Type} (why : String) : IO α := throw <| .userError why
  if let "--corpus" :: name :: rest := args then
    let want : Option (List Verdict) ← match rest with
      | [] => pure none
      | ["--expect", file] => some <$> recorded file
      | _ => fail "after the corpus herd takes only --expect <file>"
    let got ← corpus name
    IO.FS.createDirAll "runs/herd"
    IO.FS.writeFile s!"runs/herd/{name}.json" (record got)
    let bad := (want.map (unlike · got)).getD []
    for p in bad do IO.eprintln p
    IO.println <| "herd: " ++ if bad.isEmpty then s!"pass, {got.length} tests"
      else s!"fail, {got.length} tests, differences: {bad.length}"
    return if bad.isEmpty then 0 else 1
  let [test] := args | fail "herd takes one litmus test"
  unless (← FilePath.pathExists test) && !(← FilePath.isDir test) do fail s!"{test}: no such test"
  let path ← IO.FS.realPath test
  let args ← sealed [((path.parent.getD "/").toString, "/t")]
  let code ← docker (args.push s!"/t/{path.fileName.getD ""}")
  unless code == 0 do fail s!"{test}: herd7's exit code is {code}"
  IO.println "herd: pass, 1 test"
  return 0

/-- the `sha256sum` line of an input; a folder has the digest that `deps.toml` gives a source -/
def input (path : String) : IO String := do
  let text ← if ← FilePath.isDir path then hashes path else IO.FS.readFile path
  return s!"{← sha256 text}  {path}"

/-- how many tests have each verdict, and how many a flag -/
def counts (vs : List Verdict) : Lean.Json :=
  .mkObj <| [("tests", Lean.toJson vs.length), ("flagged", Lean.toJson (vs.countP (!·.flags.isEmpty)))] ++
    ["Always", "Never", "Sometimes"].map fun w => (w, Lean.toJson (vs.countP (·.verdict == w)))

/-- the inputs of `evidence/m0.json` -/
def inputs : IO (List String) := do
  (["deps.toml", "docker/Dockerfile"] ++ (← litmus ["tests/litmus"]) ++ ["vendor/herdtools7", "vendor/linux"]).mapM input

/-- what is wrong with the verdicts of `evidence/m0.json`, short of running herd7 again: each corpus has
its tests, each verdict its counts and its pins, the kernel's tests say the same in their `Result:` line,
and our own are the recorded ones -/
def wrong (j : Lean.Json) : IO (List String) := do
  let (model, tool) ← labels
  let runs : List (String × List Verdict) ← corpora.mapM fun (name, _) =>
    return (name, ← IO.ofExcept (j.getObjValAs? _ name))
  let mut bad := []
  for (name, vs) in runs do
    unless vs.map (·.test) == (← litmus ((corpora.lookup name).getD [])) do
      bad := bad ++ [s!"{name}: not the tests of the corpus"]
    for v in vs do
      let word := if v.pos == 0 then "Never" else if v.neg == 0 then "Always" else "Sometimes"
      unless v.verdict == word do bad := bad ++ [s!"{v.test}: {v.verdict}, with counts {v.pos} and {v.neg}"]
      unless v.model == model && v.tool == tool do bad := bad ++ [s!"{v.test}: another model or tool"]
      if name == "kernel" then
        -- a deadlock has no execution
        let result := "Result: " ++ if v.pos + v.neg == 0 then "DEADLOCK" else word
        unless ((← IO.FS.readFile v.test).splitOn "\n").contains (" * " ++ result) do
          bad := bad ++ [s!"{v.test}: no line {result}"]
  unless j.getObjValD "counts" == .mkObj (runs.map fun (name, vs) => (name, counts vs)) do
    bad := bad ++ ["counts: not those of the verdicts"]
  return bad ++ unlike (← recorded "tests/litmus/expected.json") ((runs.lookup "own").getD [])

/-- `wm evidence m0`: herd7 on both corpora, into `evidence/m0.json`; `--check` compares the inputs of
every record with the tree, every source with its pin, and the verdicts of `m0` with what is known of them -/
def evidence (args : List String) : IO UInt32 := do
  let fail {α : Type} (why : String) : IO α := throw <| .userError why
  match args with
  | ["m0"] =>
    let names := ["kernel", "own"]
    let inputs ← inputs
    -- not an image that only has the tag
    discard <| sealed [] true
    let runs ← names.mapM fun name => do
      discard <| herd ["--corpus", name]
      let text ← IO.FS.readFile s!"runs/herd/{name}.json"
      let vs : List Verdict ← IO.ofExcept (Lean.Json.parse text >>= Lean.fromJson?)
      return (name, text.trimAscii, vs)
    let list (xs : List String) := "[\n  " ++ ",\n  ".intercalate (xs.map fun x => (Lean.toJson x).compress) ++ "\n]"
    let fields := [("commands", list (names.map ("lake exe wm herd --corpus " ++ ·))), ("inputs", list inputs),
      ("counts", (Lean.Json.mkObj (runs.map fun (name, _, vs) => (name, counts vs))).compress)] ++
      runs.map fun (name, text, _) => (name, text.toString)
    IO.FS.createDirAll "evidence"
    IO.FS.writeFile "evidence/m0.json" <|
      "{\n" ++ ",\n".intercalate (fields.map fun (k, v) => s!"\"{k}\": {v}") ++ "\n}\n"
    IO.println s!"evidence: pass, {(runs.map fun (_, _, vs) => vs.length).sum} tests, {inputs.length} inputs"
    return 0
  | ["--check"] =>
    let mut bad := if (← fetch ["--verify"]) == 0 then 0 else 1
    unless ← FilePath.pathExists "evidence/m0.json" do fail "evidence/m0.json: missing"
    let files := ((← FilePath.readDir "evidence").toList.map (·.path)).filter (·.extension == some "json")
    let mut all := 0
    for f in files do
      let text ← IO.FS.readFile f
      let (j, kept) ← match (do let j ← Lean.Json.parse text; return (j, ← j.getObjValAs? (List String) "inputs")) with
        | .ok r => pure r
        | .error e => fail s!"{f}: {e}"
      let m0 := f.fileName == some "m0.json"
      let now ← if m0 then inputs else kept.filterMapM fun (l : String) => do
        let path := (l.drop 66).toString
        if ← FilePath.pathExists path then return some (← input path) else return none
      -- without the pins as an input, a new pin would not make it stale
      let pins := if kept.any (·.drop 66 == "deps.toml") then [] else ["deps.toml: not an input"]
      let ps := pins ++ differ ("\n".intercalate kept) ("\n".intercalate now) ++ (← if m0 then wrong j else pure [])
      for p in ps do IO.eprintln s!"{f}: {p}"
      all := all + kept.length
      bad := bad + ps.length
    IO.println <| "evidence: " ++ if bad == 0 then s!"pass, {all} inputs of {files.length} records"
      else s!"fail, differences: {bad}"
    return if bad == 0 then 0 else 1
  | _ => fail "evidence takes m0 or --check"

/-- the subcommands of `lake exe wm` -/
def names : List String :=
  ["fetch", "herd", "verdict", "agree", "cat", "gen", "prog", "lines", "map", "kbuild", "bench",
   "mutate", "evidence", "docs"]

/-- the subcommands that do something so far -/
def commands : List (String × (List String → IO UInt32)) := [("fetch", fetch), ("herd", herd), ("evidence", evidence)]

/-- runs the subcommand that the first argument names -/
def main (args : List String) : IO UInt32 := do
  let name := args.headD "wm"
  match commands.lookup name with
  | some run =>
    try run (args.drop 1) catch e =>
      IO.eprintln e
      IO.println s!"{name}: fail"
      return 1
  | none =>
    IO.eprintln s!"{name}: fail, {if names.contains name then "not built yet" else "no such command"}"
    return 1
