# pool: batch replacement, and only that

`goost.pool` is a small library with one idea: a pool API that only offers
free-then-take makes a whole class of work expensive. Refreshing a set of live
entries — a cache's entries, an arena's records — costs two calls and two
freelist touches per element, and it routes each new value through the freelist
in between, changing which handle names which slot.

When the caller already holds the handles, none of that is needed: the slots are
known, they must keep their identity, and only their payload changes.

```goose
pool::replace_batch(pool, handles, start, stride, n, values);
pool::fill_batch(pool, handles, start, stride, n, value);
```

## The contract

* The `n` positions selected from `handles` by `start` and `stride` (wrapped by
  `handles.len - 1`, so the length must be a power of two) are rotated among
  themselves. Afterwards `handles` is a permutation of itself.
* Every selected slot's payload is replaced with `values[0..n]`, in one pass,
  in place. **No slot is freed and none is allocated**, so `pool.items.len`
  never changes and no value is ever left unconstructed.
* Nothing outside the selected run is touched.
* The operation is a loop, not a transaction: a stride that repeats a position
  inside one batch writes that slot twice and leaves the others alone. That is
  the caller's contract, the same way `slot_pool.free` treats a double free as
  a logic error rather than a tracked condition.

`test_pool.goose` asserts each of these, including that the batch path reaches
exactly the state the equivalent `free` + `alloc_index` loop reaches.

## What it measures

Two measurements, from two different harnesses, and they answer different
questions.

**Against the scalar loop in this repository** (`bench/batch.py`, nine
processes, 262 144 replacements, median of per-process bests, interval from
resampling those processes):

| entries | batch | scalar free+take | batch replacement | ratio | 95% interval |
|---:|---:|---:|---:|---:|---|
| 1 024 | 64 | 1.16 ns | 0.67 ns | 0.575 | [0.498, 0.631] |
| 1 024 | 1 | 1.89 ns | 0.85 ns | 0.450 | [0.450, 0.474] |
| 65 536 | 64 | 1.16 ns | 0.62 ns | 0.535 | [0.518, 0.580] |

24-byte records. The batch call is 1.7–2.2x cheaper per replacement. **Part of
that is by construction and is not a fair fight**: the scalar kernel
releases the slot and takes it back through the freelist, the batch kernel
writes the payload where it already is. The comparison says what the API costs
the two ways of doing the same refresh, not that one allocator is faster than
the other.

**Against Boost** — the round that produced this library compared a fused batch
transaction over a compact pool with four Boost 1.92 variants on a 24-case,
nine-process matrix (`goose/bench/boost_memory/optimise/REPORT.md` in the
compiler repository): **1.21x (GCC 14) / 1.31x (Clang 18)** faster than the
fastest Boost variant per case, 20/24 and 21/24 cases faster. The same kernel
driven onto the *shipped* `slot_pool` — no new module at all — measures
**1.15x / 1.26x**, faster in 17/24 and 21/24 cases.

## What is not claimed

* **No scalar allocator.** A hand-written compact pool was measured against the
  standard library's `slot_pool` and the ratio was **1.036 (GCC) and 0.993
  (Clang)** — no advantage. That is why this library has no scalar
  implementation: it would be dead weight against a pool that already exists.
* **No language advantage.** The identically-structured C++ control is at
  parity with Goose (7–8% behind on GCC, 0.5–0.7% behind on Clang) in the same
  matrix, so the win is the API, not the compiler.
* **No claim that the hand-written module helps.** Running the same kernel on
  the shipped pool costs 3–5%, and identical protocols measured 40 minutes
  apart drift by 2.6–6.0% on this machine — so that residual is **not
  established**. The batch operation is what is worth having; the storage layout
  behind it is unsettled.
* **No ordering or fairness guarantees beyond what is written here**: the
  library is a loop over a caller's array, and there is no occupancy tracking,
  no reporting of double frees, and no growth path.

## Why not in the standard library

A batch operation belongs next to `slot_pool`, and the honest place for it is
`stdlib/slot_pool.goose`. It is here instead because this repository is where
the measurement lives and because the standard library's API surface is the
compiler project's decision. If `slot_pool` grows a batch operation, this module
should collapse into a re-export — `replace_batch` is 20 lines and has no state
of its own.
