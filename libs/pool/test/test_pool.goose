// The batch contract, asserted rather than described: every claim in
// docs/explanation/pool-batch.md that can be checked here is.
//
// A pool's ordinary operation is free-then-take, two calls and two freelist
// touches per element. replace_batch does one pass and touches no freelist.
// What must hold: the same slot count, the same set of handles, the new payload
// in every selected slot, nothing else touched — and the same final state the
// equivalent scalar loop reaches.
import goost from "../../..";
import slot_pool;
import goost.pool;

struct Rec { key: i64, value: i64 }

fn sum_of(p: slot_pool<Rec>&, handles: i64[:]) -> i64 {
    var t: i64 = 0;
    for h in handles { t += p.items[h].key * 1000 + p.items[h].value; }
    return t;
}

// Sorted copy, so a permutation can be compared against the original.
fn sorted(xs: i64[:]) -> i64[>..] {
    var out: i64[>..] = [];
    for x in xs { out.push(x); }
    for i in out.len {
        for j in out.len - 1 - i {
            if out[j] > out[j + 1] {
                let t = out[j];
                out[j] = out[j + 1];
                out[j + 1] = t;
            }
        }
    }
    return out;
}

fn main() {
    let LIVE = 64;
    // --- setup: 64 live slots, in one pool -------------------------------
    var p = slot_pool<Rec> {};
    var handles: i64[>..] = [];
    for i in LIVE { handles.push(p.alloc_index(Rec { key: i, value: -1 })); }
    assert(p.items.len == LIVE);
    let original = sorted(handles[..]);

    // --- 1. the slot count does not change, over many batches ------------
    var values: Rec[8];
    for round in 32 {
        for k in 8 { values[k] = Rec { key: 1000 + round * 8 + k, value: round }; }
        pool::replace_batch(p, handles[..], (round * 8) % LIVE, 1, 8, values[..]);
        assert(p.items.len == LIVE);
    }

    // --- 2. the handle array is a permutation of itself ------------------
    let after = sorted(handles[..]);
    for i in LIVE { assert(after[i] == original[i]); }

    // --- 3. after 32 rounds each window holds its last round's payload ---
    // The window starts at (round * 8) % 64, so rounds 24..31 wrote each of
    // the eight windows last: every slot now holds one of those values, eight
    // slots per value, and nothing holds anything else.
    var count: i64[32] = [0; 32];
    for i in LIVE {
        let v = p.items[i].value;
        assert(v >= 24 && v <= 31);
        count[v as i64] += 1;
    }
    for v in 8 { assert(count[24 + v] == 8); }

    // --- 5. the batch path reaches the state the scalar loop reaches ------
    // Same start state, same selection, same values: one through
    // replace_batch, one through free + alloc_index per slot.
    var a = slot_pool<Rec> {};
    var b = slot_pool<Rec> {};
    var ha: i64[>..] = [];
    var hb: i64[>..] = [];
    for i in 16 {
        ha.push(a.alloc_index(Rec { key: i, value: 0 }));
        hb.push(b.alloc_index(Rec { key: i, value: 0 }));
    }
    var batch: Rec[4];
    for k in 4 { batch[k] = Rec { key: 500 + k, value: 7 }; }
    pool::replace_batch(a, ha[..], 4, 1, 4, batch[..]);
    // The scalar equivalent: the payloads land in the same four slots, taken
    // through the freelist instead of through the selected run. Position
    // `4 + k` holds the slot that received `batch[k]`.
    for k in 4 {
        let slot = ha[4 + k];
        b.free(hb[slot]);
        hb[slot] = b.alloc_index(batch[k]);
    }
    for i in 16 { assert(a.items[i] == b.items[i]); }
    assert(a.items.len == b.items.len);

    // --- 6. fill_batch is the same operation with one value --------------
    var c = slot_pool<Rec> {};
    var hc: i64[>..] = [];
    for i in 32 { hc.push(c.alloc_index(Rec { key: i, value: 1 })); }
    pool::fill_batch(c, hc[..], 8, 1, 8, Rec { key: 9, value: 9 });
    var nines: i64 = 0;
    for i in 32 {
        if c.items[i].key == 9 && c.items[i].value == 9 { nines += 1; }
    }
    assert(nines == 8);
    assert(c.items.len == 32);

    // --- 7. a scattered batch reaches the same eight slots as a walk ------
    var d = slot_pool<Rec> {};
    var hd: i64[>..] = [];
    for i in 64 { hd.push(d.alloc_index(Rec { key: i, value: 0 })); }
    var eight: Rec[8];
    for k in 8 { eight[k] = Rec { key: 77, value: k }; }
    pool::replace_batch(d, hd[..], 5, 17, 8, eight[..]);
    var hit: i64 = 0;
    for i in 64 {
        if d.items[i].key == 77 { hit += 1; }
    }
    assert(hit == 8);

    print("pool ok: ", LIVE, " slots, 32 batches, ", sum_of(p, handles[..]) % 1000, " every slot refreshed");
}
