// FlatBuffer: append, framing with find, consume and compaction.
import goost from "..";
import goost.buffer;

fn main() {
    var b = goost::FlatBuffer { .. };
    assert(goost::size(b) == 0);
    assert(goost::append(b, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"));
    assert(goost::size(b) == 27);

    let eol = goost::find(b, "\r\n");
    assert(eol == 14);
    let line = goost::view(b)[0..eol];
    assert(line == "GET / HTTP/1.1"[..]);
    goost::consume(b, eol + 2);
    assert(goost::size(b) == 27 - 16);
    assert(goost::find(b, "\r\n\r\n") == 7);
    assert(goost::find(b, "\r\n") == 7);

    // Read the rest of the head, then the buffer is empty.
    goost::consume(b, goost::size(b));
    assert(goost::size(b) == 0);
    assert(b.data.len == 0);

    // prepare/commit is how a reactor read fills the tail.
    let region = goost::prepare(b, 8);
    assert(region.len == 8);
    for i in 8 { region[i] = 'a' + i as u8; }
    goost::commit(b, 0, 5);
    assert(goost::size(b) == 5);
    assert(goost::view(b) == "abcde"[..]);

    // Compaction moves the unread bytes to the front.
    goost::consume(b, 2);
    assert(goost::view(b) == "cde"[..]);
    goost::compact(b);
    assert(b.rd == 0);
    assert(b.data.len == 3);
    assert(goost::view(b) == "cde"[..]);

    // Capacity is a hard bound: a full buffer refuses more.
    var big = goost::FlatBuffer { .. };
    var chunk: u8[1000] = [7; 1000];
    var n = 0;
    while goost::append(big, chunk[..]) { n += 1; }
    assert(n == 4);   // 4096 / 1000
    assert(goost::size(big) == 4000);
    goost::consume(big, 1000);
    assert(goost::append(big, "x"));   // room after the consumed prefix

    print("buffer ok");
}
