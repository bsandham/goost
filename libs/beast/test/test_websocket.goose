// WebSocket: the handshake key, frame framing, masking and fragmentation.
import goost from "../../..";
import goost.beast;

// Parse result for a bare two-byte frame head.
fn head_result(b0: u8, b1: u8) -> beast::Parse {
    var raw: u8[>..] = [];
    raw.push(b0);
    raw.push(b1);
    let _, res = beast::parse_frame_head(raw[..]);
    return res;
}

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
    // Nor is an upgrade that is not a GET, or one from a version-12 client
    // (RFC 6455 §4.2.1 requires GET and Sec-WebSocket-Version 13).
    let post = "POST /ws HTTP/1.1\r\nHost: example.com\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
    let postreq, postok = beast::parse_request_head(post);
    assert(postok == beast::Parse.Ok);
    assert(!beast::is_handshake(postreq, post));
    let v12 = "GET /ws HTTP/1.1\r\nHost: example.com\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 12\r\n\r\n";
    let v12req, v12ok = beast::parse_request_head(v12);
    assert(v12ok == beast::Parse.Ok);
    assert(!beast::is_handshake(v12req, v12));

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

    // A maximal 127-form length (i64 max) parses, and frame_len
    // saturates at i64 max instead of wrapping negative once the head
    // is added — a negative total would slip past buffer-size checks.
    var maxf: u8[>..] = [];
    maxf.push(0x82);
    maxf.push(0x7f);
    maxf.push(0x7f);
    var mi: i64 = 0;
    while mi < 7 {
        maxf.push(0xff);
        mi += 1;
    }
    let mh, mok = beast::parse_frame_head(maxf[..]);
    assert(mok == beast::Parse.Ok);
    assert(mh.len == 0x7fffffffffffffff);
    assert(beast::frame_len(mh) == 0x7fffffffffffffff);

    // Two bytes are enough to know a small frame's opcode, but not its
    // payload; the parser says NeedMore until the whole header arrives.
    let _, nok = beast::parse_frame_head(f[..1]);
    assert(nok == beast::Parse.NeedMore);

    // Frames the RFC forbids outright are Bad, not Ok: any RSV bit (no
    // extension negotiated), reserved opcodes 0x3-0x7 and 0xB-0xF, and
    // control frames that are fragmented or carry over 125 bytes.
    assert(head_result(0xc1, 0) == beast::Parse.Bad);   // RSV1
    assert(head_result(0xa1, 0) == beast::Parse.Bad);   // RSV2
    assert(head_result(0x91, 0) == beast::Parse.Bad);   // RSV3
    assert(head_result(0x83, 0) == beast::Parse.Bad);   // reserved data
    assert(head_result(0x87, 0) == beast::Parse.Bad);
    assert(head_result(0x8b, 0) == beast::Parse.Bad);   // reserved control
    assert(head_result(0x8f, 0) == beast::Parse.Bad);
    assert(head_result(0x09, 0) == beast::Parse.Bad);   // fragmented ping
    assert(head_result(0x08, 0) == beast::Parse.Bad);   // fragmented close
    assert(head_result(0x89, 126) == beast::Parse.Bad); // oversized ping
    assert(head_result(0x8a, 127) == beast::Parse.Bad); // oversized pong
    // The valid neighbours still parse: every defined opcode at len 0, a
    // 125-byte control frame, and a fragmented data frame. An extended
    // data length with the extension missing is NeedMore, not Bad.
    assert(head_result(0x80, 0) == beast::Parse.Ok);    // continuation
    assert(head_result(0x81, 0) == beast::Parse.Ok);    // text
    assert(head_result(0x82, 0) == beast::Parse.Ok);    // binary
    assert(head_result(0x88, 0) == beast::Parse.Ok);    // close
    assert(head_result(0x89, 125) == beast::Parse.Ok);  // ping at the cap
    assert(head_result(0x8a, 0) == beast::Parse.Ok);    // pong
    assert(head_result(0x01, 0) == beast::Parse.Ok);    // fragmented text
    assert(head_result(0x82, 126) == beast::Parse.NeedMore);

    // Lengths must use the minimal encoding (§5.2): the 126 form only for
    // 126..0xffff, the 127 form only above that. The boundary values on
    // each side still parse.
    var nm: u8[>..] = [];
    nm.push(0x82); nm.push(0x7e); nm.push(0x00); nm.push(0x05);
    let _, nm1 = beast::parse_frame_head(nm[..]);
    assert(nm1 == beast::Parse.Bad);       // 5 in the 126 form
    nm.clear();
    nm.push(0x82); nm.push(0x7e); nm.push(0x00); nm.push(0x7e);
    let nmh, nm2 = beast::parse_frame_head(nm[..]);
    assert(nm2 == beast::Parse.Ok && nmh.len == 126);
    nm.clear();
    nm.push(0x82); nm.push(0x7f);
    nm.push(0); nm.push(0); nm.push(0); nm.push(0);
    nm.push(0); nm.push(0); nm.push(0x01); nm.push(0x2c);
    let _, nm3 = beast::parse_frame_head(nm[..]);
    assert(nm3 == beast::Parse.Bad);       // 300 in the 127 form
    nm.clear();
    nm.push(0x82); nm.push(0x7f);
    nm.push(0); nm.push(0); nm.push(0); nm.push(0);
    nm.push(0); nm.push(0x01); nm.push(0x00); nm.push(0x00);
    let nmh2, nm4 = beast::parse_frame_head(nm[..]);
    assert(nm4 == beast::Parse.Ok && nmh2.len == 65536);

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

    // A negative payload length is a caller bug; the head writers clamp
    // it to 0 rather than wrapping it into a non-minimal length form.
    var neg: u8[>..] = [];
    var zero: u8[>..] = [];
    beast::write_frame_head(neg, beast::OP_TEXT, true, -1, 0x11223344, true);
    beast::write_frame_head(zero, beast::OP_TEXT, true, 0, 0x11223344, true);
    assert(neg[..] == zero[..]);
    neg.clear(); zero.clear();
    beast::write_frame_head(neg, beast::OP_BINARY, true, -100, 0, false);
    beast::write_frame_head(zero, beast::OP_BINARY, true, 0, 0, false);
    assert(neg[..] == zero[..]);
    var ndst: u8[32] = [0; 32];
    var no = beast::out(ndst[..]);
    beast::put_frame_head(no, beast::OP_TEXT, true, -1, 0x11223344, true);
    var zdst: u8[32] = [0; 32];
    var zo = beast::out(zdst[..]);
    beast::put_frame_head(zo, beast::OP_TEXT, true, 0, 0x11223344, true);
    assert(ndst[..no.at] == zdst[..zo.at]);
    assert(beast::frame_head_len(-1, false) == 2);
    assert(beast::frame_head_len(-1, true) == 6);

    print("websocket ok");
}
