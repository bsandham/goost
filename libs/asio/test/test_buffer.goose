// FlatBuffer: append, framing with find, consume and compaction.
import goost from "../../..";
import goost.buffer;

fn main() {
    var b = asio::FlatBuffer { .. };
    assert(asio::size(b) == 0);
    assert(asio::append(b, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"));
    assert(asio::size(b) == 27);

    let eol = asio::find(b, "\r\n");
    assert(eol == 14);
    let line = asio::view(b)[0..eol];
    assert(line == "GET / HTTP/1.1"[..]);
    asio::consume(b, eol + 2);
    assert(asio::size(b) == 27 - 16);
    assert(asio::find(b, "\r\n\r\n") == 7);
    assert(asio::find(b, "\r\n") == 7);

    // Read the rest of the head, then the buffer is empty.
    asio::consume(b, asio::size(b));
    assert(asio::size(b) == 0);
    assert(b.data.len == 0);

    // prepare/commit is how a reactor read fills the tail.
    let region = asio::prepare(b, 8);
    assert(region.len == 8);
    for i in 8 { region[i] = 'a' + i as u8; }
    asio::commit(b, 0, 5);
    assert(asio::size(b) == 5);
    assert(asio::view(b) == "abcde"[..]);

    // Compaction moves the unread bytes to the front.
    asio::consume(b, 2);
    assert(asio::view(b) == "cde"[..]);
    asio::compact(b);
    assert(b.rd == 0);
    assert(b.data.len == 3);
    assert(asio::view(b) == "cde"[..]);

    // Capacity is a hard bound: a full buffer refuses more.
    var big = asio::FlatBuffer { .. };
    var chunk: u8[1000] = [7; 1000];
    var n = 0;
    while asio::append(big, chunk[..]) { n += 1; }
    assert(n == 4);   // 4096 / 1000
    assert(asio::size(big) == 4000);
    asio::consume(big, 1000);
    assert(asio::append(big, "x"));   // room after the consumed prefix

    // prepare after compaction: the reserved region starts at the
    // compacted length, not the pre-compaction one (which crashed).
    var tail = asio::FlatBuffer { .. };
    var fill: u8[1000] = [7; 1000];
    for i in 4 { assert(asio::append(tail, fill[..])); }
    asio::consume(tail, 3990);
    let region2 = asio::prepare(tail, 200);
    assert(region2.len == 200);
    for i in 5 { region2[i] = 'v' + i as u8; }
    asio::commit(tail, tail.data.len - region2.len, 5);
    assert(asio::size(tail) == 15);
    let kept = asio::view(tail);
    for i in 10 { assert(kept[i] == 7); }
    assert(kept[10..15] == "vwxyz"[..]);

    print("buffer ok");
}
