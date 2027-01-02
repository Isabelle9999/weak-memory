/-- the subcommands of `lake exe wm` -/
def names : List String :=
  ["fetch", "herd", "verdict", "agree", "cat", "gen", "prog", "lines", "map", "kbuild", "bench",
   "mutate", "evidence", "docs"]

/-- the subcommands that do something so far -/
def commands : List (String × (List String → IO UInt32)) := []

def main (args : List String) : IO UInt32 := do
  let name := args.headD "wm"
  match commands.lookup name with
  | some run => run (args.drop 1)
  | none =>
    IO.eprintln s!"{name}: fail, {if names.contains name then "not built yet" else "no such command"}"
    return 1
