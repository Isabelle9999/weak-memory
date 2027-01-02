import Lake.Toml.Decode
import Lake.Toml.Load

open Lake Toml System

/-- one `[[source]]` of `deps.toml` -/
structure Source where
  name : String
  url : String
  commit : String
  sha256 : String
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

/-- `wm fetch`: every source into `vendor/` at its pin; `--verify` only checks -/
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
  IO.println s!"fetch: {if bad == 0 then "pass" else "fail"}, {all.size - bad} of {all.size} sources at their pins"
  return if bad == 0 then 0 else 1

/-- runs docker: its exit code -/
def docker (args : Array String) (out : IO.Process.Stdio := .inherit) : IO UInt32 := do
  (← IO.Process.spawn { cmd := "docker", args, stdin := .null, stdout := out, stderr := out }).wait

/-- `wm herd <file>`: herd7's own output on one litmus test, from its image, which is built if missing -/
def herd (args : List String) : IO UInt32 := do
  let fail {α : Type} (why : String) : IO α := throw <| .userError why
  let [test] := args | fail "herd takes one litmus test"
  unless (← FilePath.pathExists test) && !(← FilePath.isDir test) do fail s!"{test}: no such test"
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
  let tag := s!"weak-memory-herd7:{commit.take 12}"
  unless (← docker #["image", "inspect", tag] .null) == 0 do
    unless (← docker #["build", "--build-arg", s!"REV={commit}", "-f", "docker/Dockerfile", "-t", tag,
        "vendor/herdtools7"]) == 0 do fail s!"{tag}: the build failed"
  let path ← IO.FS.realPath test
  let code ← docker #["run", "--rm", "--network", "none", "--memory", memory, "--cap-drop", "ALL", "--read-only",
    "--pids-limit", "256", "-v", s!"{← IO.FS.realPath "vendor/linux/tools/memory-model"}:/model:ro",
    "-v", s!"{path.parent.getD "/"}:/t:ro", tag, "-conf", "linux-kernel.cfg", s!"/t/{path.fileName.getD ""}"]
  unless code == 0 do fail s!"{test}: herd7's exit code is {code}"
  IO.println "herd: pass, 1 test"
  return 0

/-- the subcommands of `lake exe wm` -/
def names : List String :=
  ["fetch", "herd", "verdict", "agree", "cat", "gen", "prog", "lines", "map", "kbuild", "bench",
   "mutate", "evidence", "docs"]

/-- the subcommands that do something so far -/
def commands : List (String × (List String → IO UInt32)) := [("fetch", fetch), ("herd", herd)]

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
