# `goost.pool` reference

One operation, added to the standard library's own `slot_pool`. Written by hand
from [`libs/pool/batch.goose`](https://github.com/bsandham/goost/blob/main/libs/pool/batch.goose) — if this page
disagrees with the source, the source is right.

```goose
import goost from "../goost";
import slot_pool;
import goost.pool;
```

## What this module is not

There is no second allocator here. `slot_pool` — allocate, free, reuse — stays
the scalar API, unchanged, and this library does not compete with it: a
re-implementation with the same performance would be dead weight. What is added
is the one thing a free/take pair cannot express, replacing the payload of a set
of **live** slots in one pass, keeping their identity and touching no freelist.

## `replace_batch`

```goose
inline fn replace_batch<T>(p: slot_pool<T>&, handles: i64[:], start: i64,
                           stride: i64, n: i64, values: T[:])
```

Replace the payloads of `n` live slots with `values[0..n]`.

| parameter | contract |
|---|---|
| `p` | the pool the handles belong to |
| `handles` | indices into `p.items`. **`handles.len` must be a power of two**; it is the mask `stride` wraps on |
| `start` | first selected position in `handles` |
| `stride` | step between selected positions. An odd stride on a power-of-two length always gives distinct positions |
| `n` | how many slots this batch replaces |
| `values` | the new payloads; `values.len >= n` |

Afterwards `handles` **is a permutation of itself**: the selected positions have
been rotated, so the same slots are reached through different positions and a
caller that wants a slot's new position reads it back out of the array. Nothing
outside the selected run moves. No slot is freed or allocated, so
`p.items.len` is unchanged.

Guards, not errors: `handles.len` is 0 or a power of two, `0 < n <= handles.len`,
`values.len >= n`. A stride that repeats a position inside one batch writes one
slot twice and leaves the others alone — the caller's contract, exactly as
`slot_pool.free` treats a double free.

## `fill_batch`

```goose
inline fn fill_batch<T>(p: slot_pool<T>&, handles: i64[:], start: i64,
                        stride: i64, n: i64, value: T)
```

The same selection and the same permutation, for one value written to every
selected slot — clearing or resetting a batch.

## Cost

Both are `inline fn` and are plain loops: one pass over the selected run, no
allocation, no branch on a freelist. The measurements against the scalar
free/take loop, with intervals, are in
[the batch benchmark](../explanation/pool-batch.md) — including what the note
does **not** claim.
