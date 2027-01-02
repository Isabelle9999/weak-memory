import tests.Axioms
import tests.Fingerprints
import tests.Source

/-! rules of the files beside `Wm/`: the two registries, the build's options and ci's gates -/

/-- only imports, and axioms printed under a guard -/
def printed : List String → Bool
  | "import" :: _ :: ws => printed ws
  | "#guard_msgs" :: "in" :: "#print" :: "axioms" :: _ :: ws => printed ws
  | ws => ws.isEmpty

/-- every command that starts with `#` is under a guard that compares all of its output -/
def guarded : List String → Bool
  | "#guard_msgs" :: "in" :: _ :: ws => guarded ws
  | w :: ws => !w.startsWith "#" && guarded ws
  | [] => true

/-- a lakefile sets its options on one line, this one -/
def options (src : String) : Bool :=
  (src.splitOn "\n").filter (fun l => ["implicit", "options", "args"].any fun w => l.toLower.contains w) ==
    ["  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`relaxedAutoImplicit, false⟩, ⟨`warningAsError, true⟩]"]

/-- `check.sh` and ci's matrix have every gate -/
def gated (check ci : String) : Bool :=
  let gates := ["build", "lint", "axioms", "tests", "agree", "mutation", "docs", "evidence", "audit", "workflows", "policy"]
  (check.splitOn "\n").contains s!"gates=({" ".intercalate gates})" &&
    (ci.splitOn "\n").contains s!"        gate: [{", ".intercalate gates}]" && !ci.contains "exclude"

#guard printed (words (strip "import Wm\n\n/-! a -/\n/-- info: x -/\n#guard_msgs in\n#print axioms N.a\n"))
#guard !printed (words "#check N.a")
#guard !printed (words "#print axioms N.a")
#guard !printed (words "#guard_msgs (drop info) in #print axioms N.a")
#guard !printed (words "#guard_msgs in #print axioms N.a example := N.b")
#guard guarded (words "import Wm example : 1 = 1 := N.a #guard_msgs in #check N.a")
#guard !guarded (words "#check N.a")
#guard !guarded (words "#guard_msgs (drop info) in #check N.a")

-- the files as they are, then each with a rule broken
#eval do
  let read (f : String) : IO String := IO.FS.readFile f
  let be (what : String) (got want : Bool) : IO Unit := unless got == want do throw <| IO.userError what
  be "tests/Axioms.lean: not only guarded axioms" (printed (words (strip (← read "tests/Axioms.lean")))) true
  be "tests/Fingerprints.lean: a bare command" (guarded (words (strip (← read "tests/Fingerprints.lean")))) true
  let lake ← read "lakefile.lean"
  be "lakefile.lean: other options" (options lake) true
  for (a, b) in [("⟨`autoImplicit, false⟩, ", ""), ("`autoImplicit, false", "`autoImplicit, true"),
      ("lean_exe wm where", "lean_exe wm where\n  moreLeanArgs := #[\"-DautoImplicit=true\"]")] do
    be s!"options: {b}" (options (lake.replace a b)) false
  let check ← read "check.sh"
  let ci ← read ".github/workflows/ci.yml"
  be "ci.yml: not every gate of check.sh" (gated check ci) true
  for (a, b) in [("tests, ", ""), ("fail-fast: false", "fail-fast: false\n      exclude: [{gate: tests}]")] do
    be s!"ci: {b}" (gated check (ci.replace a b)) false
  be "a gate gone from both" (gated (check.replace "docs " "") (ci.replace "docs, " "")) false
