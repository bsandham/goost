// Session buffers without an allocator.
//
// Asio hands out asio::streambuf, which grows by allocating. Goose cannot
// allocate and does not need to: a session's buffer is a fixed-capacity
// array inside the session's own storage, and the protocol layer reads and
// writes it in place. FlatBuffer is that buffer, with the two cursors and
// the compaction such a buffer needs. Fixed capacity also means a slow
// client cannot make the server's memory grow — backpressure is the
// capacity, not a policy.

namespace asio;

let BUFFER_CAP: i64 = 4096;

// `data[..rd]` has been consumed; `data[rd..]` is unread input.
struct FlatBuffer {
    data: u8[..BUFFER_CAP] = [],
    rd: i64 = 0,
}

fn size(b: FlatBuffer) -> i64 { return b.data.len - b.rd; }
fn capacity(b: FlatBuffer) -> i64 { return BUFFER_CAP; }
fn full(b: FlatBuffer) -> bool { return b.data.len >= BUFFER_CAP; }

fn view(b: FlatBuffer&) -> const u8[:] {
    return b.data[b.rd..b.data.len];
}

// Move the unread bytes to the front and forget the consumed prefix. Source
// and destination overlap and the destination starts first, so one ordered
// slice move is correct and replaces the byte loop.
fn compact(b: FlatBuffer&) {
    guard b.rd > 0 else { return; }
    let n = b.data.len - b.rd;
    b.data[..n].move_from(b.data[b.rd..b.rd + n]);
    b.data.resize(n, 0);
    b.rd = 0;
}

fn clear(b: FlatBuffer&) {
    b.data.clear();
    b.rd = 0;
}

fn consume(b: FlatBuffer&, n: i64) {
    b.rd += n;
    if b.rd >= b.data.len {
        b.data.clear();
        b.rd = 0;
    }
}

fn append(b: FlatBuffer&, bytes: const u8[:]) -> bool {
    if b.data.len + bytes.len > BUFFER_CAP { compact(b); }
    if b.data.len + bytes.len > BUFFER_CAP { return false; }
    b.data.append(bytes);
    return true;
}

// Reserve n bytes at the end for a read, returning the region to read
// into. Commit how much of it the kernel filled with commit().
fn prepare(b: FlatBuffer&, n: i64) -> u8[:] {
    // Compact first: compaction shrinks data.len, so any base captured
    // before it is stale and slicing with it is out of range.
    if b.data.len + n > BUFFER_CAP { compact(b); }
    let old = b.data.len;
    var want = old + n;
    if want > BUFFER_CAP { want = BUFFER_CAP; }
    if want <= old { return b.data[old..old]; }
    b.data.resize(want, 0);
    return b.data[old..want];
}

fn commit(b: FlatBuffer&, old: i64, got: i64) {
    b.data.resize(old + got, 0);
}

// The first occurrence of `needle` in the unread bytes, as an offset from
// the read cursor, or -1.
fn find(b: FlatBuffer, needle: const u8[:]) -> i64 {
    let n = b.data.len - b.rd;
    let m = needle.len;
    guard m > 0 && n >= m else { return -1; }
    var i: i64 = b.rd;
    while i + m <= b.data.len {
        var k: i64 = 0;
        while k < m && b.data[i + k] == needle[k] { k += 1; }
        if k == m { return i - b.rd; }
        i += 1;
    }
    return -1;
}
