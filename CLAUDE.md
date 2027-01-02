# CLAUDE.md

This file provides guidance to Claude Code when working with code in this
repository. Claude Code loads it at the start of every session; read it in
full before anything else. The task you are given is self-contained: there
are no planning documents in this repository to look for, and none to ask
for. If a precondition in your task does not hold, stop and report instead
of working around it.

## Project

**weak-memory.** Prove lock-free code correct under weak memory models, in
Lean 4, for every execution the model allows.

No model is restated. A cat evaluator reads at pinned commits:

- the kernel's own model files (LKMM);
- herdtools7's files for RC11 (C, C++ and Rust), x86-TSO, RISC-V and Arm.

Its verdicts agree with herd7's on the kernel's litmus tests and on the pinned
corpora. On top of the evaluator sit:

- readable definitions of each model, proved equal to it;
- the model interface, and pattern theorems proved once from it;
- a small kernel-C fragment with herd7's two-stage semantics;
- program theorems.

The core result is the publication theorem: data written with plain accesses,
then published by a marked store, is fixed for every reader that sees the store.
Its sites are the kernel's pointer key, the user-namespace ID map and ext4's group
count at Linux v7.3, and Rust's `OnceLock`. The other patterns follow.

Four things are true by construction, and every change must keep them so:

- The pinned model files are the only definition of each model. Nothing here
  restates or edits them, and none is committed.
- herd7 at the pin is the reference for verdicts. A recorded herd7 verdict is
  never edited.
- The C, or the Rust, at the pinned commit is the reference for every program model,
  through its line table.
- Every number in the documents comes from a recorded run.

A fifth is measured, never assumed. On every test of the pinned corpora, the
evaluator's verdict equals herd7's, or the test is recorded as undecided.

The engineering rule is the least amount of files and the least amount of
code that does the job completely. There are two toolchains:

- **Lean 4**, pinned in `lean-toolchain` to the toolchain of the Mathlib
  release pinned in `lake-manifest.json`. All code is Lean, the command-line
  tool included. `check.sh` only calls commands.
- **herd7**, built from herdtools7 at the pin inside `docker/Dockerfile`. It
  is used only for reference verdicts.

Every external input is pinned in `deps.toml`:

- the kernel, herdtools7 and Rust commits;
- the corpus commits;
- the image digests and package versions;
- the per-test time limit and the memory cap.

Prefer a function to a framework, a file to a package, and deleting to adding.

## behavior
do not guess silently. state assumptions before acting.
if anything is ambiguous, ask instead of choosing.
if a simpler solution exists, say so before implementing.
if the request seems wrong or overcomplicated, say so.
do not act certain when uncertain.
report what you read in full vs sampled, with line counts. never call a sampled file read.

## code style
minimum code to solve the problem. no extra features.
no abstractions for one-time use.
short names.
no decorative dividers. no emoji.
comments: plain lowercase, a word or two, no full sentences.
no all-caps in comments or output.
match existing style when editing existing code.

## scope and diffs
only change what the task requires.
touch as few files as possible. create only files actually needed.
broad rewrites vs. targeted fix work follow exactly to instructions.
do not refactor, reformat, or fix neighboring issues unless asked. mention them separately.
preserve existing structure unless changing it is required.

## reading code
read surrounding code before editing.
identify local conventions before introducing new patterns.
before defining anything new, search for an existing equivalent and show the raw search output.
name the existing artifact in this repo whose shape you are mirroring.
if nothing in the repo resembles your new definition, treat that as a design defect until proved otherwise.
precedence for design decisions: this repo first, then established libraries (Lean core, Batteries, Mathlib; for what a model means, the pinned model files and herd7), then papers. never lift a shape from a paper into this codebase without checking how this codebase already expresses it.
if context is missing, say so.

## verify and clean up
turn the task into checks before writing code: a bug gets a test that fails first, a new rule gets a test that breaks it, a refactor keeps the same tests passing before and after.
for a task with several steps, write the plan as steps that each name the command that verifies them.
loop until the checks pass. never weaken, skip or delete a check to make it pass; fix the code.
no error handling for cases that cannot happen. no options, flags or settings nobody asked for.
if the change is 200 lines and could be 50, rewrite it before reporting. would a senior engineer call it overcomplicated? then simplify.
remove what your own change made unused: imports, variables, functions, files. leave older dead code and mention it.
every changed line traces to the task.

## Repository layout

```
CLAUDE.md  README.md  LICENSE  THIRD_PARTY_NOTICES.md
.gitignore  .gitattributes  lean-toolchain  lakefile.lean  lake-manifest.json
check.sh  deps.toml
.github/workflows/ci.yml  .github/dependabot.yml
docker/Dockerfile  herd7 built from herdtools7 at the pin, base pinned by digest
Wm.lean            the library root
Wm/
  Exec.lean        events, executions, the relation algebra, decidable checks
  Cat/             Syntax, Parse, Eval: the cat front end
  Litmus/          C, C11, X86, Riscv, Arm, Enum: litmus formats, candidate
                   executions, verdicts
  Sync.lean        the model interface and the pattern theorems; names no model
  Lkmm/            Ast (generated), Rel, Lemmas
  Rvwmo/           Ast (generated), Rel, Lemmas; Rc11/, Tso/, Arm/ the same
  Prog.lean        the kernel-C fragment, its event semantics, program theorems
  Ptrkey.lean      the pointer key; Ext4.lean the group count; OnceLock.lean
  Userns.lean      the user-namespace program model and theorems; Userns/Spec.lean
  Map.lean         the LKMM to RISC-V mapping and its theorems
  Cli.lean         lake exe wm: fetch, herd, verdict, agree, cat, gen, prog,
                   lines, map, kbuild, bench, mutate, evidence, docs
tests/             Lean tests (#guard_msgs), Axioms.lean, Fingerprints.lean,
                   litmus/ (own tests and expected verdicts), mutants.toml,
                   survivors.txt, cat-counts.json
evidence/          <milestone>.json: heavy runs, with the hashes of their inputs
docs/              method.md; one line table per site (ptrkey.md, userns.md, ext4.md,
                   oncelock.md); agreement/ (generated)
vendor/            git-ignored: model files, kernel sources, corpora at their pins
runs/              git-ignored: herd7 and evaluator outputs, logs
private/           git-ignored; nothing in it is ever committed
```

Dependency direction:

- `Exec` → `Cat` → `Litmus` → the model folders → `Prog` → the site files, `Map` →
  `Cli`.
- `Sync` imports only `Exec`; the model folders import `Sync`.
- `Exec` and `Cat` import nothing else from `Wm`, and nothing imports `Cli`.
  A test enforces all three.

## The contract (architectural guide, not a naming requirement)

A program theorem quantifies over every execution the model allows, and says
the model raises no flag:

```lean
-- Wm/Userns.lean
theorem marked_view (v : Variant) (hv : v ≠ .plain) (n k : Nat) (hn : n ≤ 340) :
    ∀ X ∈ (Userns.prog v n k).execs, Lkmm.allows X →
      Lkmm.flags X = ∅ ∧
      ∀ r < k, readsCount X r n → viewOf X r = installed n
```

A needed theorem exhibits the bad execution:

```lean
theorem plain_count_races :
    ∃ X ∈ (Userns.prog .plain 1 1).execs, Lkmm.allows X ∧
      .dataRace ∈ Lkmm.flags X ∧ readsCount X 0 1 ∧ viewOf X 0 ≠ installed 1
```

A recorded verdict:

```json
{"test": "tests/litmus/userns-plain.litmus", "model": "lkmm@c03c1a14",
 "tool": "herd7 7.59+1@42ebda15", "verdict": "Sometimes", "pos": 1, "neg": 2,
 "flags": ["data-race"]}
```

A row of the line table in `docs/userns.md`:

```
| reader loads the count | kernel/user_namespace.c:321 | unsigned extents = map->nr_extents; |
```

`wm` computes every status; none is typed:

- **agrees:** the same verdict, counts and flags as the recorded herd7 run;
- **undecided:** not finished within the limit in `deps.toml`;
- **proved:** the theorem builds, and its axioms are the allowed three;
- **needed:** its needed theorem builds.

## Build / run / verify

Everything runs in WSL (bash). herd7 and kernel builds run only in the pinned
images.

```bash
elan toolchain install $(cat lean-toolchain)   # once per machine
lake exe cache get                             # the Mathlib cache, once per toolchain
lake build                                     # the library; warnings are errors
lake exe wm fetch            # network: model files, kernel sources, herdtools7 cat files, corpora at their pins
lake exe wm fetch --verify   # every pin and file hash re-checked offline
bash check.sh                # every light gate; the merge criterion
bash check.sh tests agree    # one or more gates by name while iterating
lake exe wm herd --corpus own          # herd7 in the pinned image; --corpus kernel|lkmm|c11|x86|riscv|aarch64; --patched
lake exe wm verdict tests/litmus/userns-plain.litmus   # our verdict for one test; --model rc11|x86tso|rvwmo|aarch64
lake exe wm agree --corpus kernel      # our verdicts against the recorded herd7 verdicts
lake exe wm cat --load lkmm            # parse and check the pinned model files; --load rc11|x86tso|rvwmo|aarch64
lake exe wm gen                        # the Ast.lean of every model folder; --check fails on a stale file
lake exe wm prog --instances           # size-1 program instances against their litmus tests
lake exe wm lines --check              # line-table quotes against vendor/
lake exe wm map --instances            # compiled RISC-V tests against the LKMM verdicts
lake exe wm kbuild --patched           # the patched kernel file, x86-64 and riscv64, in the build image
lake exe wm bench exec                 # operator evaluation time against the limit in deps.toml
lake exe wm mutate                     # every mutant applied, built, tested and put back
lake exe wm evidence m8                # the heavy runs of a milestone into evidence/m8.json
lake exe wm docs                       # the generated pages
```

To elaborate one file in isolation: `lake env lean Wm/Userns.lean`.

Every `wm` command exits non-zero on failure. Its last line is
`<command>: pass` or `<command>: fail`, followed by its counts.

`bash check.sh` is the one check command. Each gate prints a status line
(`pass`, `fail` or `skip`), then its output if it fails. The last line is the
summary, and the exit code is non-zero when any gate fails. The gates:

- `build`: `lake build` from clean. Any `warning:` in the log fails it,
  deprecations included.
- `lint`: the forbidden-token check over `Wm/` outside comments, and Batteries
  `runLinter`.
- `axioms`: `tests/Axioms.lean` holds `#guard_msgs in #print axioms` for every
  exported theorem. Allowed: `propext`, `Classical.choice`, `Quot.sound`.
- `tests`: `lake test`. It covers:
  - unit tests;
  - the parse corpora and the round trip;
  - Plausible property tests;
  - fingerprints.
- `agree`: `wm agree --corpus kernel` and `--corpus own`.
- `mutation`: every mutant in `tests/mutants.toml` is applied, built and
  tested, then reverted. It fails on a survivor not listed in
  `tests/survivors.txt` with its reason, and on a score below the minimum.
- `docs`: the generated ASTs and pages equal a fresh generation, and
  `wm lines --check` passes.
- `evidence`: every recorded input hash in `evidence/` matches the tree.
- `audit`: every pin in `deps.toml` and `lake-manifest.json` is a full commit
  or digest.
- `workflows`: `actionlint`, and `zizmor` at its strictest persona,
  `auditor`.
- `policy`, over tracked and new files that are not ignored:
  - nothing under `private/`;
  - no TODO or FIXME;
  - no planning identifiers;
  - clean whitespace and spelling (`typos`);
  - commit subjects of the form `area: what changed`.

  A missing tool fails its gate instead of stopping the command.

CI runs every gate on every pull request, each as its own job on Ubuntu.
Heavy runs are not in CI:

- herd7 runs;
- corpus runs;
- kernel builds.

They run at milestone end through `wm evidence`, and the `evidence` gate
keeps their records honest.

## Architecture

Six layers, kept small:

- **Inputs.** `deps.toml` and `vendor/`: the kernel's model files and sources,
  herdtools7's cat files and the corpora, all at their pins.
- **Execution graphs.** `Wm/Exec.lean`: events, the base relations, and every
  cat operator. Each has a `Prop` face and a computable face, proved equal.
- **The cat front end.** `Wm/Cat/`: the parser and evaluator for the
  constructs the pinned files use. `let rec` is a least fixed point; `with …
  from` is an enumeration.
- **Litmus and agreement.** `Wm/Litmus/`: the litmus formats, candidate
  executions, and verdicts in herd7's form. `wm agree` compares them with the
  recorded herd7 runs.
- **Models in readable form.** `Wm/Sync.lean`, and one folder per model:
  - the interface and the pattern theorems, in `Sync`;
  - the generated ASTs;
  - readable relations, proved equal to the evaluator on those ASTs;
  - lemmas proving the model meets the interface, and needed theorems.
- **Programs.** `Wm/Prog.lean`, then the site files and `Wm/Map.lean`: program
  models with line tables, and theorems over every
  allowed execution.

Read the existing module of a layer before adding to it, and mirror the
closest one.

## Lean rules

- `warningAsError` and `autoImplicit false` are set in the lakefile.
  `warningAsError` does not cover warnings emitted while the header is
  processed, such as deprecated-module imports. So the `build` gate rebuilds
  from scratch and fails on any `warning:` in the build log, deprecations
  included.
- Every function is total, and `partial` is not used. A fixed point iterates a
  bounded number of rounds, and the bound is proved.
- `Wm/` contains no:
  - `sorry`, `admit`, `axiom`, `unsafe`, `partial`, `implemented_by`,
    `extern`, `native_decide` or `debug.skipKernelTC`;
  - metaprogram, defined or run (`#eval`, `run_cmd`, `elab`, `macro`,
    `syntax`, an elaborator attribute).

  Tests may use `#eval`. The `lint` gate refuses the rest outside comments.
- Every exported theorem has:
  - a `#guard_msgs in #print axioms` entry in `tests/Axioms.lean`;
  - a fingerprint in `tests/Fingerprints.lean`.
- Proofs about concrete executions use `decide`. Compiled evaluation is for
  tests and corpus runs only.
- A computable function, its `Prop` specification and the theorem relating them
  land in the same commit.
- Mathlib is pinned to a tagged release. It is upgraded only through its own
  bump PR.
- Use the Lean language-server tools (`lean_goal`,
  `lean_diagnostic_messages`, `lean_hover_info`, `lean_multi_attempt`) for
  proof work instead of `lake build` loops. If those tools are not in your
  tool palette, stop and report before any proof work.

## Rules during the build

- **The pinned inputs are read-only.**
  - A change of pin is its own commit, and it makes every evidence record
    stale.
  - No model file, kernel source or corpus test is copied into the repository.
    Only this project's own tests are committed.
- **Third-party code runs only in the pinned images.** herd7 runs only in its
  image, without network, under the memory cap in `deps.toml`, as a non-root
  user. Kernel builds run only in the pinned build image. Never on the host.
- **A recorded herd7 verdict is evidence.**
  - Never edit it, never exclude a failing test, and never widen the
    undecided limit to make a check pass.
  - A disagreement is fixed in the evaluator, or triaged in `docs/agreement/`
    with its evidence.
- **The model is never restated by hand.** A readable definition exists only
  beside its equality theorem against the evaluator on the generated AST.
- **A pattern theorem names no model.** It is proved from the interface in
  `Wm/Sync.lean`. A site's proof checks the theorem's conditions and does not repeat
  the ordering argument.
- **A program model changes only with its line table.** Every quote matches
  the source at the pin, and the `docs` gate checks it.
- **Program theorems:**
  - every one quantifies over every execution the model allows and states
    that no flag is raised;
  - a bounded theorem says `_upto` in its name.
- **Statuses need evidence.**
  - Every barrier or marking called necessary has a needed theorem.
  - Nothing is called proved, needed or agreeing without its evidence.
- **Numbers.** Every number in `docs/` comes from a recorded run through a
  generated page. No number is typed by hand into docs.
- `bash check.sh` green is the merge criterion. Before reporting, run the
  gates named in your task and iterate until they are green; paste their raw
  output.
- Patches and upstream reports are drafted under `private/`. The human sends
  them.
- Nothing under `private/` is ever staged or committed.
- A race found in real code that the task does not call already public is never
  committed, in a test, theorem, document or message. Write it under `private/`, and
  report it in the session.

## Repository text

This repository is public. Commit messages say specifically
what changed (`area: what changed`); PR descriptions are content only. No
TODO comments: an open question is reported in the session, not left in
code. No identifiers from any planning process in code, comments, commits,
PRs or docs. Public text names no companies, organizations, other projects,
papers or people; the exceptions are tools, dependencies and data the
repository runs or downloads, the specifications implemented, theorem names,
and license notices, which live only in `THIRD_PARTY_NOTICES.md`. Borrowed
designs are described plainly, neither credited nor claimed. Adapted MIT,
BSD or CC BY material carries its notice there. Markdown headings use
`## Title` with a space and no closing hashes.

## Session protocol

- Read this file in full first. Work only inside this repository directory
  (or the worktree you were started in); no background shells, no
  sub-agents.
- Your task is one commit. Give the HOW with `file:line` references to what
  you read, say which files you read in full and which you sampled, use
  evidenced methods only (APIs named in the task or already in the tree);
  if a method is novel, say so and stop for confirmation.
- Build missing infrastructure rather than working around it. Re-read a
  source file before revising it. If an instruction is unclear or a
  precondition fails, stop and report instead of guessing.
- Never stage anything under `private/`.
- Finish every run with: the raw output of the gates named in the task, the
  verification commands from the task and their observed output, a commit
  message ready to paste, for the last commit of a branch a PR description,
  and a design note of at most ten lines (what this commit adds, the one
  decision worth knowing, which file to read first). The human commits,
  pushes, and opens the PR; in a lane the runner commits instead.
- A lane is an unattended run of tasks by a runner kept outside this
  repository; the runner gives each session one task and the command for its
  fast gate, a quick check of the task's changes (build, lint, types, tests
  and policy); the session runs that command until it passes (a failure is
  fixed, never cleared by running the command again unchanged), and the runner
  commits the task when its own run of it passes; in a lane the session never
  commits, resets or switches branches.
- If a task cannot be done as written, end with a line that starts with
  "BLOCKED:" and gives the reason; never guess.
- Every open question is an opportunity for novelty. Any question the task
  leaves open and the sources do not settle (a choice between designs, a
  behaviour the specification does not fix, a simpler or stronger way to do
  what was asked) is reported under its own heading in the final message
  with the options and what each would change. It is never resolved
  silently, and it is never answered by picking the conventional option
  without saying so; the human decides and records it.

## Lanes

- Read this file first, in every lane session.
- Decide on the task's `DECIDED:` lines instead of asking.
- `BLOCKED:` only for a wrong path or an impossible task.
- Never edit the gates or the plan folder.
- In a lane session these rules win over the session protocol's "stop for
  confirmation".
