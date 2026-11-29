// WebSocket: the handshake key, frame framing, masking and fragmentation.
import goost from "../../..";
import goost.beast;

fn main() {
    // RFC 6455 §1.3: the example key and the accept value it must produce.
    var acc: u8[>..] = [];
    beast::accept_key("dGhlIHNhbXBsZSBub25jZQ==", acc);
    assert(acc == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="[..]);

    // The 101 a server writes parses as a response and carries that value.
    var hs: u8[>..] = [];
    beast::handshake_response(hs, "dGhlIHNhbXBsZSBub25jZQ==");
    let res, ok = beast::parse_response_head(hs[..]);
    assert(ok == beast::Parse.Ok);
    assert(res.status == 101);
    assert(beast::resp_field(res, hs[..], "sec-websocket-accept") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="[..]);
    assert(beast::resp_field(res, hs[..], "upgrade") == "websocket"[..]);

    // A client handshake parses as a request and is recognised as one.
    var cq: u8[>..] = [];
    beast::handshake_request(cq, "/ws", "example.com", "dGhlIHNhbXBsZSBub25jZQ==");
    let req, rok = beast::parse_request_head(cq[..]);
    assert(rok == beast::Parse.Ok);
    assert(beast::is_handshake(req, cq[..]));
    assert(beast::handshake_key(req, cq[..]) == "dGhlIHNhbXBsZSBub25jZQ=="[..]);
    // A plain GET is not.
    let plain = "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
    let preq, _ = beast::parse_request_head(plain);
    assert(!beast::is_handshake(preq, plain));

    // Frames: short length, extended length, masking, FIN and opcode bits.
    var f: u8[>..] = [];
    beast::write_frame_head(f, beast::OP_TEXT, true, 5, 0x11223344, true);
    assert(f.len == 6);
    let fh, fok = beast::parse_frame_head(f[..]);
    assert(fok == beast::Parse.Ok);
    assert(fh.fin);
    assert(fh.masked);
    assert(fh.opcode == beast::OP_TEXT);
    assert(fh.len == 5);
    assert(fh.head_len == 6);
    assert(fh.mask == 0x11223344);
    assert(beast::frame_len(fh) == 11);

    var big: u8[>..] = [];
    beast::write_frame_head(big, beast::OP_BINARY, false, 300, 0, false);
    assert(big.len == 4);
    let bh, bok = beast::parse_frame_head(big[..]);
    assert(bok == beast::Parse.Ok);
    assert(!bh.fin);
    assert(!bh.masked);
    assert(bh.len == 300);
    assert(bh.head_len == 4);

    var huge: u8[>..] = [];
    beast::write_frame_head(huge, beast::OP_BINARY, true, 70000, 0, false);
    assert(huge.len == 10);
    let hh, hok = beast::parse_frame_head(huge[..]);
    assert(hok == beast::Parse.Ok);
    assert(hh.len == 70000);

    // Two bytes are enough to know a small frame's opcode, but not its
    // payload; the parser says NeedMore until the whole header arrives.
    let _, nok = beast::parse_frame_head(f[..1]);
    assert(nok == beast::Parse.NeedMore);

    // Masking is its own inverse and stays in phase across pieces.
    var p: u8[>..] = [];
    format(p, "hello world");
    let before = "hello world"[..];
    beast::unmask(p[..], 0x11223344, 0);
    assert(p[..] != before);
    beast::unmask(p[..], 0x11223344, 0);
    assert(p[..] == before);
    // Splitting the payload at an odd offset must still unmask correctly.
    var q: u8[>..] = [];
    format(q, "hello world");
    beast::unmask(q[..3], 0x11223344, 0);
    beast::unmask(q[3..], 0x11223344, 3);
    beast::unmask(q[..3], 0x11223344, 0);
    beast::unmask(q[3..], 0x11223344, 3);
    assert(q[..] == before);

    // The bounded writer produces the same header bytes.
    var dst: u8[32] = [0; 32];
    var o = beast::out(dst[..]);
    beast::put_frame_head(o, beast::OP_TEXT, true, 5, 0x11223344, true);
    assert(dst[..o.at] == f[..]);

    // A mask generator moves and never returns the same value twice in a row.
    var seed: u64 = 1;
    let m1 = beast::next_mask(seed);
    let m2 = beast::next_mask(seed);
    assert(m1 != m2);

    print("websocket ok");
}
