// The batch replacement for slot pools.
//
// A pool's ordinary operation is a pair: free one slot, take one slot. For a
// cache or an arena that refreshes a set of live entries, that pair is two
// calls and two freelist touches per element, and the identity of the slot
// changes hands through the freelist in between. When the caller already holds
// the handles of the entries it wants to refresh, neither is necessary: the
// slots are known, they must keep their identity, and only their payload
// changes.
//
// replace_batch is that operation. It is the only thing this module adds; the
// scalar API is the standard library's slot_pool, unchanged.
namespace pool;
import slot_pool;

// Replace the payload of `n` live slots, selected by `start` and `stride` from
// `handles`, with `values[0..n]`. One pass, no free, no allocation, and the
// slot count does not change.
//
//   pool    the slot_pool the handles belong to
//   handles indices into pool.items; `handles.len` must be a power of two, and
//           it is the mask the stride wraps on
//   start   first selected position in handles
//   stride  step between selected positions; the n positions must be distinct
//           (an odd stride on a power-of-two length always is)
//   n       how many slots this batch replaces
//   values  the n new payloads; `values.len` must equal n
//
// Afterwards `handles` is a permutation of itself: the selected positions have
// been rotated, so the same slots are reached through different positions, and
// a caller that wants the new identity of a slot reads it back out of the
// array. Nothing outside the selected run moves, and no slot is freed or
// allocated, so `pool.items.len` is unchanged.
//
// `inline` because it is the hot path and because the payload store wants the
// caller's element type in view; it is a plain loop, not a transaction with
// rollback, so a stride that repeats a position inside one batch writes one
// slot twice and leaves the others alone — the caller's contract, not an
// error, exactly as `slot_pool.free` treats a double free.
inline fn replace_batch<T>(p: slot_pool<T>&, handles: i64[:], start: i64,
                           stride: i64, n: i64, values: T[:]) {
    let mask = handles.len - 1;
    guard handles.len > 0 && (handles.len & mask) == 0;
    guard n > 0 && n <= handles.len && values.len >= n;
    // Rotate the selected positions first, so the payload writes below land in
    // slots whose identity has already moved on: this is what makes the batch
    // a replacement rather than an overwrite of the caller's own handles.
    var lo = start & mask;
    var hi = (start + (n - 1) * stride) & mask;
    for k in n / 2 {
        let tmp = handles[lo];
        handles[lo] = handles[hi];
        handles[hi] = tmp;
        lo = (lo + stride) & mask;
        hi = (hi - stride) & mask;
    }
    var at = start & mask;
    for k in n {
        p.items[handles[at]] .= values[k];
        at = (at + stride) & mask;
    }
}

// The same replacement for one value used for every selected slot: the common
// case of clearing or resetting a batch.
inline fn fill_batch<T>(p: slot_pool<T>&, handles: i64[:], start: i64,
                        stride: i64, n: i64, value: T) {
    let mask = handles.len - 1;
    guard handles.len > 0 && (handles.len & mask) == 0;
    guard n > 0 && n <= handles.len;
    var lo = start & mask;
    var hi = (start + (n - 1) * stride) & mask;
    for k in n / 2 {
        let tmp = handles[lo];
        handles[lo] = handles[hi];
        handles[hi] = tmp;
        lo = (lo + stride) & mask;
        hi = (hi - stride) & mask;
    }
    var at = start & mask;
    for k in n {
        p.items[handles[at]] .= value;
        at = (at + stride) & mask;
    }
}
