// Scalar free/take against the batch replacement, in nanoseconds per element.
//
// One process runs both kernels over the same trace: `ops` replacements of a
// `live`-entry pool, taken in runs of `batch` from a striding cursor. The scalar
// kernel frees each slot and takes it back (two calls and two freelist touches
// per element); the batch kernel calls pool::fill_batch once per run. Only the
// replacement loop is timed; pass 0 warms and the process reports its best pass,
// which bench.py takes a median of across processes.
//
// Usage: batch <live> <batch> <ops>
import goost from "../../..";
import slot_pool;
import goost.pool;
import os;

let PASSES: i64 = 4;

struct Rec { key: i64, value: i64 }

fn integer(s: u8[:]) -> i64 {
    var v: i64 = 0;
    for ch in s { if ch >= '0' && ch <= '9' { v = v * 10 + (ch - '0'); } }
    return v;
}

// free + alloc_index per slot: what a pool API offers without a batch call.
fn kernel_scalar(p: slot_pool<Rec>&, handles: i64[:], ops: i64, batch: i64) -> i64 {
    let mask = handles.len - 1;
    let rounds = ops / batch;
    var best: i64 = 0;
    for pass in PASSES {
        var start: i64 = 0;
        var base: i64 = 0;
        let t0 = clock_ns();
        for r in rounds {
            var at = start;
            for k in batch { p.free(handles[at]); at = (at + 1) & mask; }
            at = start;
            for k in batch {
                handles[at] = p.alloc_index(Rec { key: base + k, value: base });
                at = (at + 1) & mask;
            }
            start = (start + batch) & mask;
            base += batch;
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (best == 0 || ns < best) { best = ns; }
    }
    print("scalar,warm,", best, ",", p.items.len + handles[0]);
    return best;
}

// One call per run, no freelist traffic, the same slots keep their identity.
fn kernel_batch(p: slot_pool<Rec>&, handles: i64[:], ops: i64, batch: i64) -> i64 {
    let mask = handles.len - 1;
    let rounds = ops / batch;
    var best: i64 = 0;
    for pass in PASSES {
        var start: i64 = 0;
        var base: i64 = 0;
        let t0 = clock_ns();
        for r in rounds {
            pool::fill_batch(p, handles, start, 1, batch, Rec { key: base, value: base });
            start = (start + batch) & mask;
            base += batch;
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (best == 0 || ns < best) { best = ns; }
    }
    print("batch,warm,", best, ",", p.items.len + handles[0]);
    return best;
}

fn main() {
    let argv = args();
    if argv.len < 4 { print("usage: batch <live> <batch> <ops>"); return; }
    let live = integer(argv[1]);
    let batch = integer(argv[2]);
    let ops = integer(argv[3]);
    if live < 1 || (live & (live - 1)) != 0 { print("live must be a power of two"); return; }
    if batch < 1 || batch > live { print("batch out of range"); return; }
    if ops < batch || ops % batch != 0 { print("ops must be a positive multiple of batch"); return; }

    var p = slot_pool<Rec> {};
    var handles: i64[>..] = [];
    for i in live { handles.push(p.alloc_index(Rec { key: i, value: 0 })); }
    let before = p.items.len;
    kernel_scalar(p, handles[..], ops, batch);
    kernel_batch(p, handles[..], ops, batch);
    // Both kernels replace in place, so the table never grew.
    assert(p.items.len == before);
}
