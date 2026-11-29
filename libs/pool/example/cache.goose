// A fixed-size record cache whose entries are refreshed in batches.
//
// Every entry is a slot in a slot_pool; the handle array names the live
// entries. A refresh round replaces the payload of a run of entries and
// touches no freelist at all — the slots keep their identity, which is what a
// cache wants: the table is stable and the values move under it.
import goost from "../../..";
import slot_pool;
import goost.pool;

let ENTRIES: i64 = 64;
let BATCH: i64 = 8;
let ROUNDS: i64 = 16;

struct Entry { key: i64, value: i64, stamp: i64 }

fn main() {
    // Live handles, in the pool.
    var pool = slot_pool<Entry> {};
    var handles: i64[>..] = [];
    for i in ENTRIES { handles.push(pool.alloc_index(Entry { key: i, value: -1, stamp: -1 })); }

    var refreshed: i64 = 0;
    for round in ROUNDS {
        let start = (round * BATCH) % ENTRIES;
        // The new value of every entry in the batch, built where it is used.
        var fresh: Entry[BATCH];
        for k in BATCH {
            fresh[k] = Entry { key: start + k, value: round * 100 + k, stamp: round };
        }
        pool::replace_batch(pool, handles[..], start, 1, BATCH, fresh[..]);
        refreshed += BATCH;
    }

    // Nothing was allocated or freed, so the table is the size it started at.
    var checksum: i64 = 0;
    for i in pool.items.len {
        let e = pool.items[i];
        checksum += e.key * 31 + e.value * 7 + e.stamp;
    }
    print("cache: entries=", pool.items.len, " refreshed=", refreshed,
          " rounds=", ROUNDS, " checksum=", checksum);
}
