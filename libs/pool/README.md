# pool

Batch replacement for Goose's own pools.

The scalar pool in Goose is the standard library's `slot_pool`: allocate, free,
reuse. This library does not replace it and does not compete with it — the
scalar API is `slot_pool`'s, unchanged, and a second allocator with the same
performance would be dead weight. What `pool` adds is the one operation the
free/take pair cannot express: replace the payload of a set of live slots in one
pass, keeping their identity and touching no freelist.

```goose
import goost from "../goost";
import slot_pool;
import goost.pool;

var cache = slot_pool<Entry> {};
var handles: i64[>..] = [];
...
pool::replace_batch(cache, handles[..], start, stride, n, fresh[..]);
```

| file | what it is |
|---|---|
| `libs/pool/batch.goose` | `replace_batch` and `fill_batch`: one pass, no free, no allocation |
| `libs/pool/test/test_pool.goose` | the contract, asserted: permutation, payloads, no growth, equivalence to the scalar loop |
| `libs/pool/example/cache.goose` | a fixed-size record cache refreshed in batches |
| `libs/pool/bench/batch.{goose,py}` | scalar free/take against the batch call, ns per replacement, with an interval |
| `docs/explanation/pool-batch.md` | the contract, the numbers, and what is **not** claimed |

The design note, the measurements against Boost, and the limits are in
[`docs/explanation/pool-batch.md`](../../docs/explanation/pool-batch.md). The API is
[`docs/reference/pool.md`](../../docs/reference/pool.md). Run it:

```sh
goose run libs/pool/example/cache.goose
python3 libs/pool/bench/batch.py --processes 9 --live 1024 --batch 64
```
