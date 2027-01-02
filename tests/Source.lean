import Wm
import Wm.Cli
import Lean.Elab.Command

/-! rules of the source tree that the compiler does not check -/

open Lean Elab Command System

/-- the source without comments and strings, same line numbers -/
def strip (s : String) : String := Id.run do
  let mut out := ""
  let mut depth := 0
  let mut line := false
  let mut str := false
  let mut raw := none
  let mut skip := 0
  let cs := s.toList.toArray
  for i in [0:cs.size] do
    let c := cs[i]!
    let d := cs[i + 1]?.getD ' '
    if c == '\n' then out := out.push c; line := false; skip := 0
    else if skip > 0 then skip := skip - 1
    else if line then pure ()
    else if str then
      let n := raw.getD 0
      if c == '\\' && raw.isNone then skip := 1
      else if c == '"' && (cs.extract (i + 1) (i + 1 + n)).toList == List.replicate n '#' then
        str := false; raw := none; skip := n
    else if c == '/' && d == '-' then depth := depth + 1; skip := 1
    else if depth > 0 then
      if c == '-' && d == '/' then depth := depth - 1; skip := 1
    else if c == '-' && d == '-' then line := true
    else if d == '"' && (c == '\\' || c == '\'' && cs[i + 2]? == some '\'') then skip := 1
    else if c == '"' then str := true; out := out.push ' '
    else
      out := out.push c
      if c == 'r' && (i == 0 || !isIdRest cs[i - 1]!) then
        let n := ((cs.extract (i + 1) (i + 9)).toList.takeWhile (· == '#')).length
        if cs[i + 1 + n]? == some '"' then str := true; raw := some n; skip := n + 1
  return out

/-- the words of a line, dots and primes included -/
def words (l : String) : List String :=
  (l.splitToList fun c => !(isIdRest c || c == '.' || c == '#')).filter (· ≠ "")

def forbidden : List String :=
  ["sorry", "admit", "axiom", "unsafe", "partial", "implemented_by", "extern", "native_decide",
   "debug.skipKernelTC", "run_cmd", "run_elab", "run_meta", "run_tac", "elab", "elab_rules", "by_elab",
   "command_elab", "term_elab", "macro", "macro_rules", "syntax", "#eval", "warningAsError",
   "maxHeartbeats", "maxRecDepth", "nolint"]

/-- what each layer may import from `Wm`; a file not listed is a program site -/
def layers : List (String × List String) :=
  let models := ["Lkmm", "Rvwmo", "Rc11", "Tso", "Arm"]
  [("Exec", []), ("Cat", ["Exec", "Cat"]), ("Litmus", ["Exec", "Cat", "Litmus"]), ("Sync", ["Exec"])] ++
  models.map (fun m => (m, ["Exec", "Cat", "Litmus", "Sync", m])) ++
  [("Prog", ["Exec", "Cat", "Litmus", "Sync"] ++ models)]

/-- what is wrong with the text of one file: `top` is its layer -/
def check (path top src : String) : List String := Id.run do
  let mut bad := []
  for (l, i) in ((strip src).splitToList (· == '\n')).zipIdx do
    let at_ := s!"{path}:{i + 1}: "
    let ws := words l
    for w in ws do
      if forbidden.contains w then bad := (at_ ++ w) :: bad
    match ws.filter (!["public", "meta", "all"].contains ·) with
    | "import" :: m :: _ =>
      if m.startsWith "Wm." && top ≠ "Cli" then
        let t := (m.splitToList (· == '.'))[1]!
        let allowed := (layers.lookup top).map (·.contains t) |>.getD true
        if t == "Cli" || !allowed then bad := (at_ ++ "may not import " ++ m) :: bad
    | _ => pure ()
  return bad.reverse

/-- the constants of a file that it declares with the word `theorem` -/
def theorems (src : String) (ns : Array Name) : CoreM (Array Name) := do
  let ls := ((strip src).splitToList (· == '\n')).toArray
  ns.filterM fun n => do
    unless (← getConstInfo n) matches .thmInfo _ do return false
    if isPrivateName n || n.isInternalDetail then return false
    let some r ← findDeclarationRanges? n | return false
    return (ls.extract (r.range.pos.line - 1) r.selectionRange.pos.line).any (words · |>.contains "theorem")

#guard strip "a -- b\nc /- d\n/- e -/ -/ f \"g -- \\\" h\" i" == "a \nc \n f   i"
#guard check "x" "Exec" "-- sorry\ndef a := \"axiom\"" == []
#guard check "x" "Exec" "theorem a : p := by sorry" == ["x:1: sorry"]
#guard check "x" "Cat" "def q := '\"'\npartial def f := 1" == ["x:2: partial"]
#guard check "x" "Cat" "def q := r\"\\\"\npartial def f := 1" == ["x:2: partial"]
#guard check "x" "Exec" "@[term_elab a] def f := 1" == ["x:1: term_elab"]
#guard check "x" "Exec" "import Wm.Cat.Syntax" == ["x:1: may not import Wm.Cat.Syntax"]
#guard check "x" "Sync" "import Wm.Exec\nimport Wm.Lkmm.Rel" == ["x:2: may not import Wm.Lkmm.Rel"]
#guard check "x" "Userns" "import Wm.Sync\nimport all Wm.Cli" == ["x:2: may not import Wm.Cli"]
#guard check "Wm.lean" "" "import Wm.Exec\nimport Wm.Cli" == ["Wm.lean:2: may not import Wm.Cli"]

@[simp] theorem N.a : 1 = 1 ↔ True := by simp
private theorem N.b : True := trivial

run_cmd do
  let ns := ((← getEnv).constants.map₂.toList.map (·.1)).toArray
  let ts ← liftCoreM (theorems (← getFileMap).source ns)
  unless ts == #[``N.a] do throwError "theorems finds {ts}"

run_cmd do
  let mut bad := #[]
  let known ← ["tests/Axioms.lean", "tests/Fingerprints.lean"].mapM fun (f : String) => do
    return (f, words (strip (← IO.FS.readFile f)))
  let env ← getEnv
  let mods := env.header.moduleNames
  -- imports come before their importer
  let root := (mods.idxOf? `Wm).getD 0
  for p in (← FilePath.walkDir "Wm").push "Wm.lean" do
    if p.extension == some "lean" then
      let src ← IO.FS.readFile p
      let parts := (p.withExtension "").components
      let top := parts.getD 1 ""
      bad := bad ++ check p.toString top src
      let i := (mods.idxOf? (parts.foldl .str .anonymous)).getD mods.size
      if i > root && top ≠ "Cli" then bad := bad.push s!"{p} is not reached from Wm.lean"
      if h : i < env.header.moduleData.size then
        for n in ← liftCoreM (theorems src env.header.moduleData[i].constNames) do
          for (f, names) in known do
            unless names.contains n.toString do bad := bad.push s!"{p}: {n} is not in {f}"
  let allowed := [``propext, ``Classical.choice, ``Quot.sound]
  for (m, d) in mods.zip env.header.moduleData do
    if m.getRoot == `Wm then
      for n in d.constNames do
        let extra := (← liftCoreM (collectAxioms n)).filter (!allowed.contains ·)
        unless extra.isEmpty do bad := bad.push s!"{n} uses {extra}"
  unless bad.isEmpty do throwError String.intercalate "\n" bad.toList
