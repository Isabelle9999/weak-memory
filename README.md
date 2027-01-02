# weak-memory

**Status: in progress. Nothing is proved yet.** So far the inputs are pinned, and herd7's
verdicts on the kernel's litmus tests and on five of our own are recorded in
[`evidence/m0.json`](evidence/m0.json). Everything else below says that it is planned.

Verification of lock-free code under weak memory consistency in Lean 4, for
Linux, C/C++, Rust, Arm, RISC-V and x86.

## The problem

One thread fills in some data, then sets a flag. Another thread sees the flag and
reads the data.

```c
/* writer */                    /* reader */
data = 42;                      if (READ_ONCE(ready)) {
smp_wmb();                              smp_rmb();
WRITE_ONCE(ready, 1);                   use(data);
                                }
```

Without the two barriers, the reader can see the flag and still read the old data.
The compiler and the CPU are both allowed to reorder these accesses, and tests
rarely catch it. A memory model says exactly which outcomes are possible. The goal is
to prove, from those models, that real code rules out the bad ones.

## The main theorem, to be proved

**If data is written with ordinary accesses and then published by a write barrier and a
marked store, every reader that sees the store with a marked load can treat the data as
fixed after a read barrier.** A release store and an acquire load do the same without
separate barriers. There is no data race, and the reader sees exactly what was published.

It is meant to hold for any amount of data and any number of readers, and also when the
data grows and is published again. Code that reads published data could then be verified
as if it were sequential.

The theorem will be proved once, from a short list of what a memory model must guarantee
(`Wm/Sync.lean`). Each model will then be proved to guarantee it.

## Planned results

None of these is proved yet. The last column is what each proof is expected to show.

| code | pattern | model | expected |
|---|---|---|---|
| Linux pointer key, `lib/vsprintf.c` | published once | LKMM | correct |
| Linux user-namespace ID map, `kernel/user_namespace.c` | published once | LKMM | data race as written; correct once the count is marked |
| ext4 group count, `fs/ext4/resize.c` | published as it grows | LKMM | data race as written; correct once the count is marked |
| Rust `OnceLock` | published once | RC11 | correct |
| Rust `Arc` reference count | ownership transfer | RC11 | correct |
| Linux superblock wake-up, `fs/super.c` | two-way signalling | LKMM | correct |
| Linux file descriptor table, `fs/file.c` | safe freeing (RCU) | LKMM | correct |
| Linux seqcount, `include/linux/seqlock.h` | read, then validate | LKMM | correct |

Linux is v7.3 and Rust is 1.101.0. Every barrier called necessary will also have a
theorem that exhibits the bad execution without it.

The planned statement for the ID map, for up to 340 entries and any number of readers:

```lean
theorem marked_view (v : Variant) (hv : v ≠ .plain) (n k : Nat) (hn : n ≤ 340) :
    ∀ X ∈ (Userns.prog v n k).execs, Lkmm.allows X →
      Lkmm.flags X = ∅ ∧
      ∀ r < k, readsCount X r n → viewOf X r = installed n
```

In words: in every execution the kernel's model allows, there is no data race, and
every reader that sees `n` entries sees exactly the `n` that were installed.

## Try it

You need [elan](https://github.com/leanprover/elan). The first build downloads
Mathlib's cache.

```bash
git clone https://github.com/Isabelle9999/weak-memory.git
cd weak-memory
lake exe cache get
lake build          # builds the library and the command
lake exe wm fetch   # downloads the model files and sources at their pinned commits
```

Ask herd7 what the kernel's memory model allows for a small test. This needs Docker, and
the first run builds herd7's image:

```bash
lake exe wm herd tests/litmus/userns-plain.litmus   # the ID map as written
lake exe wm herd tests/litmus/userns-once.litmus    # with the count marked
```

The first prints `Observation userns-plain Sometimes` and `Flag data-race`: the bad
outcome is possible. The second prints `Never`, with no flag. The evaluator in Lean that
will answer the same question, `lake exe wm verdict`, is not built yet.

## Use it on your own code

Once the theorems exist:

1. Find the pattern your code uses in `Wm/Sync.lean`.
2. Write the program model, with a table tying each line to the source.
   `Wm/Ptrkey.lean` and `docs/ptrkey.md` will be the smallest example.
3. Prove the theorem's conditions hold, without repeating the ordering argument.

## What you will have to trust

- **The proofs:** Lean's kernel and its three standard axioms. CI checks the axioms of
  every exported theorem.
- **The memory models:** the published model files, read unchanged at pinned commits.
  Nothing here restates a model by hand.
- **The reader of those files:** its verdicts will be compared with herd7's on every test
  of the pinned corpora. A test it does not finish will be listed as undecided, never as
  agreeing.
- **The step from source to model:** each program will be modelled by hand. A command
  will check every quoted line against the source, and the smallest case of each
  program against a litmus test.

## Limits

- The proofs will be about the models. They will say nothing about a CPU or compiler
  that breaks its own model.
- They will cover safety only: a reader that spins is not shown to finish.
- Accesses of mixed sizes, GPUs and Power are not covered.
- RC11 is a research model of C11 atomics, not the text of the C, C++ or Rust
  standards.

## Where things are

| path | what |
|---|---|
| `deps.toml` | every outside input at its pin |
| `Wm/Cli.lean` | the `wm` command |
| `tests/litmus/` | our litmus tests and herd7's verdicts on them |
| `evidence/` | the recorded herd7 runs |

Where the rest will be:

| path | what |
|---|---|
| `Wm/Sync.lean` | what a model must guarantee, and the pattern theorems |
| `Wm/Lkmm/`, `Wm/Rc11/`, `Wm/Tso/`, `Wm/Rvwmo/`, `Wm/Arm/` | the five models |
| `Wm/Userns.lean` and the other site files | the programs and their theorems |
| `Wm/Map.lean` | the kernel's RISC-V barriers, proved to keep the guarantee |
| `Wm/Cat/`, `Wm/Litmus/` | the reader for model files and litmus tests |
| `docs/method.md` | the method in full |

`bash check.sh` runs every check that CI runs.

## License

MIT. The model files, sources and test corpora keep their own licences and are
downloaded, not included. See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
