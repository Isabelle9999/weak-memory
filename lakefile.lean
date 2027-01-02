import Lake
open Lake DSL

package «weak-memory» where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`relaxedAutoImplicit, false⟩, ⟨`warningAsError, true⟩]

require mathlib from git
  "https://github.com/leanprover-community/mathlib4" @ "v4.37.1"

@[default_target]
lean_lib Wm where
  globs := #[.andSubmodules `Wm]

@[test_driver]
lean_lib tests where
  globs := #[.submodules `tests]

@[default_target]
lean_exe wm where
  root := `Wm.Cli
