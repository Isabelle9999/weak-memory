# weak-memory

**Status: in progress.** This page describes the finished project. No result below is
proved yet.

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
rarely catch it. A memory model says exactly which outcomes are possible. This
repository proves, from those models, that real code rules out the bad ones.

## The main theorem

**If data is written with ordinary accesses and then published by a marked store,
every reader that sees the store can treat the data as fixed.** There is no data
race, and the reader sees exactly what was published.

It holds for any amount of data and any number of readers, and also when the data
grows and is published again. So code that reads published data can be verified as
if it were sequential.

The theorem is proved once, from a short list of what a memory model must guarantee
([`Wm/Sync.lean`](Wm/Sync.lean)). Each model is then proved to guarantee it.

## Results

| code | pattern | model | result |
|---|---|---|---|
| Linux pointer key, `lib/vsprintf.c` | published once | LKMM | correct |
| Linux user-namespace ID map, `kernel/user_namespace.c` | published once | LKMM | data race as written; correct once the count is marked |
| ext4 group count, `fs/ext4/resize.c` | published as it grows | LKMM | data race as written; correct once the count is marked |
| Rust `OnceLock` | published once | RC11 | correct |
| Rust `Arc` reference count | ownership transfer | RC11 | correct |
| Linux superblock wake-up, `fs/super.c` | two-way signalling | LKMM | correct |
| Linux file descriptor table, `fs/file.c` | safe freeing (RCU) | LKMM | correct |
| Linux seqcount, `include/linux/seqlock.h` | read, then validate | LKMM | correct |

Linux is v7.3 and Rust is 1.101.0. For every barrier called necessary, there is also
a theorem that exhibits the bad execution without it.

The ID map result, for up to 340 entries and any number of readers:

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
lake build          # checks every proof
lake exe wm fetch   # downloads the model files and sources at their pinned commits
```

Ask what a memory model allows for a small test:

```bash
lake exe wm verdict tests/litmus/userns-plain.litmus   # the ID map as written
lake exe wm verdict tests/litmus/userns-once.litmus    # with the count marked
```

The first answers `Sometimes`, with a `data-race` flag: the bad outcome is possible.
The second answers `Never`, with no flag.

## Use it on your own code

1. Find the pattern your code uses in [`Wm/Sync.lean`](Wm/Sync.lean).
2. Write the program model, with a table tying each line to the source.
   [`Wm/Ptrkey.lean`](Wm/Ptrkey.lean) and [`docs/ptrkey.md`](docs/ptrkey.md) are the
   smallest example.
3. Prove the theorem's conditions hold. The ordering argument is already done.

## What you have to trust

- **The proofs:** Lean's kernel and its three standard axioms. CI prints the axioms of
  every exported theorem.
- **The memory models:** the published model files, read unchanged at pinned commits.
  Nothing here restates a model by hand.
- **The reader of those files:** its verdicts are compared with herd7's on every test
  of the pinned corpora. A test it does not finish is listed as undecided, never as
  agreeing. The counts are in [`docs/agreement/`](docs/agreement/).
- **The step from source to model:** each program is modelled by hand. A command
  checks every quoted line against the source, and the smallest case of each
  program against a litmus test.

## Limits

- The proofs are about the models. They say nothing about a CPU or compiler that
  breaks its own model.
- They cover safety only: a reader that spins is not shown to finish.
- Accesses of mixed sizes, GPUs and Power are not covered.
- RC11 is a research model of C11 atomics, not the text of the C, C++ or Rust
  standards.

## Where things are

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
