// WebSocket (RFC 6455): Beast's websocket::stream, split into the pieces a
// Goose program can own.
//
// Beast keeps the handshake, the frame codec and the masking buffer inside
// `websocket::stream<NextLayer>`, which reads and writes through the socket
// itself. Goose has no closures to drive an internal read loop, so the same
// work is three explicit steps the session's state machine sequences:
//
//     let head, res = beast::parse_frame_head(buf[..used]);   // framing
//     ...                                                      // payload
//     beast::write_frame_head(out, beast::OP_PONG, 0, 0, false);
//
// The handshake is `handshake_response` on the server and
// `handshake_request` on the client; both are pure functions over buffers.
// A server accepts masked frames and writes unmasked ones, as the RFC
// requires, and a client does the opposite.
namespace beast;
import .sha1;
import .http;
import base64;

// RFC 6455 §1.3: the key the client offers is hashed with this GUID.
let WS_GUID: const u8[:] = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

let OP_CONT: u8 = 0x0;
let OP_TEXT: u8 = 0x1;
let OP_BINARY: u8 = 0x2;
let OP_CLOSE: u8 = 0x8;
let OP_PING: u8 = 0x9;
let OP_PONG: u8 = 0xA;

let FIN: u8 = 0x80;
let MASK_BIT: u8 = 0x80;

// Sec-WebSocket-Accept: base64(SHA-1(key + GUID)), as RFC 6455 §4.2.2 says.
fn accept_key(key: const u8[:], out: u8[>..]&) {
    var msg: u8[>..] = [];
    format(msg, key);
    format(msg, WS_GUID);
    var digest: u8[>..] = [];
    sha1(msg[..], digest);
    base64::encode(out, digest[..]);
}

// A client handshake. `key` is the base64 nonce the caller generated; a
// server's reply must carry `accept_key(key)`.
fn handshake_request(out: u8[>..]&, target: const u8[:], host: const u8[:], key: const u8[:]) {
    format(out, "GET ", target, " HTTP/1.1\r\n");
    write_field(out, "Host", host);
    write_field(out, "Upgrade", "websocket");
    write_field(out, "Connection", "Upgrade");
    write_field(out, "Sec-WebSocket-Key", key);
    write_field(out, "Sec-WebSocket-Version", "13");
    end_head(out);
}

// The server's 101 reply to an accepted handshake.
fn handshake_response(out: u8[>..]&, key: const u8[:]) {
    var accept: u8[>..] = [];
    accept_key(key, accept);
    format(out, "HTTP/1.1 101 Switching Protocols\r\n");
    write_field(out, "Upgrade", "websocket");
    write_field(out, "Connection", "Upgrade");
    write_field(out, "Sec-WebSocket-Accept", accept[..]);
    end_head(out);
}

// Does this parsed request ask for a WebSocket upgrade? RFC 6455 §4.2.1:
// the request is a GET carrying Sec-WebSocket-Version 13, alongside the
// Upgrade/Connection tokens and the client's key.
fn is_handshake(head: Request, buf: const u8[:]) -> bool {
    if head.method != Method.Get { return false; }
    if !has_token(req_field(head, buf, "Upgrade"), "websocket") { return false; }
    if !has_token(req_field(head, buf, "Connection"), "upgrade") { return false; }
    if !eq(req_field(head, buf, "Sec-WebSocket-Version"), "13") { return false; }
    return req_field(head, buf, "Sec-WebSocket-Key").len > 0;
}

fn handshake_key(head: Request, buf: const u8[:]) -> const u8[:] {
    return req_field(head, buf, "Sec-WebSocket-Key");
}

// ---- frames --------------------------------------------------------------

struct FrameHead {
    fin: bool,
    opcode: u8,
    masked: bool,
    mask: u32,
    len: i64,
    head_len: i64,          // 2, 4, 6 or 14 bytes
}

// Parse a frame header. Payload lengths of 126 and 127 use the extended
// forms; 127 is read as a 64-bit length and rejected when it would not fit an
// i64, which no payload this library handles does. Frames the RFC forbids
// outright are Parse.Bad, not the caller's problem: a set RSV bit (no
// extension is negotiated), a reserved opcode (0x3-0x7, 0xB-0xF), a
// control frame that is fragmented or carries over 125 bytes (§5.5), and
// a non-minimal length encoding (§5.2: the 126 form for a length under
// 126, or the 127 form for a length that fits the 126 form).
fn parse_frame_head(buf: const u8[:]) -> FrameHead, Parse {
    if buf.len < 2 { return FrameHead { .. }, Parse.NeedMore; }
    var fh = FrameHead { .. };
    fh.fin = (buf[0] & FIN) != 0;
    fh.opcode = buf[0] & 0x0f;
    fh.masked = (buf[1] & MASK_BIT) != 0;
    let short = buf[1] & 0x7f;
    if (buf[0] & 0x70) != 0 { return FrameHead { .. }, Parse.Bad; }
    if (fh.opcode >= 0x3 && fh.opcode <= 0x7) || fh.opcode >= 0xb {
        return FrameHead { .. }, Parse.Bad;
    }
    if fh.opcode >= OP_CLOSE && (!fh.fin || short > 125) {
        return FrameHead { .. }, Parse.Bad;
    }
    var at: i64 = 2;
    if short < 126 {
        fh.len = short;
    } else if short == 126 {
        if buf.len < 4 { return FrameHead { .. }, Parse.NeedMore; }
        fh.len = (buf[2] as i64) * 256 + (buf[3] as i64);
        if fh.len < 126 { return FrameHead { .. }, Parse.Bad; }
        at = 4;
    } else {
        if buf.len < 10 { return FrameHead { .. }, Parse.NeedMore; }
        var len: i64 = 0;
        var i: i64 = 2;
        while i < 10 {
            if len > (0x7fffffffffffffff >> 8) { return FrameHead { .. }, Parse.Bad; }
            len = len * 256 + buf[i];
            i += 1;
        }
        if len <= 0xffff { return FrameHead { .. }, Parse.Bad; }
        fh.len = len;
        at = 10;
    }
    if fh.masked {
        if buf.len < at + 4 { return FrameHead { .. }, Parse.NeedMore; }
        fh.mask = (buf[at] as u32) | ((buf[at + 1] as u32) << 8) |
                  ((buf[at + 2] as u32) << 16) | ((buf[at + 3] as u32) << 24);
        at += 4;
    }
    fh.head_len = at;
    return fh, Parse.Ok;
}

// How many bytes the whole frame occupies. Saturates at i64 max: a
// maximal 127-form length plus the head would otherwise wrap negative,
// and callers comparing against their buffer size must see "too big",
// never a small or negative total.
fn frame_len(fh: FrameHead) -> i64 {
    if fh.len > 0x7fffffffffffffff - fh.head_len {
        return 0x7fffffffffffffff;
    }
    return fh.head_len + fh.len;
}

fn write_frame_head(out: u8[>..]&, opcode: u8, fin: bool, len: i64, mask: u32, masked: bool) {
    // A negative length is a caller bug; 0 is the only safe encoding
    // (casting it to u8 would wrap into a non-minimal length form).
    let len = if len < 0 { 0 } else { len };
    var b0 = opcode & 0x0f;
    if fin { b0 |= FIN; }
    var mb: u8 = 0;
    if masked { mb = MASK_BIT; }
    if len < 126 {
        out.push(b0);
        out.push(mb | (len as u8));
    } else if len <= 0xffff {
        out.push(b0);
        out.push(mb | 126);
        out.push(((len >> 8) & 0xff) as u8);
        out.push((len & 0xff) as u8);
    } else {
        out.push(b0);
        out.push(mb | 127);
        var sh: i64 = 56;
        while sh >= 0 {
            out.push(((len >> sh) & 0xff) as u8);
            sh -= 8;
        }
    }
    if masked {
        out.push((mask & 0xff) as u8);
        out.push(((mask >> 8) & 0xff) as u8);
        out.push(((mask >> 16) & 0xff) as u8);
        out.push(((mask >> 24) & 0xff) as u8);
    }
}

fn mask_byte(m0: u8, m1: u8, m2: u8, m3: u8, phase: i64) -> u8 {
    if phase == 0 { return m0; }
    if phase == 1 { return m1; }
    if phase == 2 { return m2; }
    return m3;
}

// XOR the payload with its mask, in place. `at` is the payload's position in
// the frame, so a payload decoded in pieces keeps the mask in phase. The four
// mask bytes are unpacked once and the body runs four bytes per iteration:
// with a shift per byte, a 64-byte frame paid 64 variable shifts.
fn unmask(data: u8[:], mask: u32, at: i64) {
    let m0 = (mask & 0xff) as u8;
    let m1 = ((mask >> 8) & 0xff) as u8;
    let m2 = ((mask >> 16) & 0xff) as u8;
    let m3 = ((mask >> 24) & 0xff) as u8;
    var i: i64 = 0;
    while i < data.len && ((at + i) & 3) != 0 {
        data[i] = data[i] ^ mask_byte(m0, m1, m2, m3, (at + i) & 3);
        i += 1;
    }
    while i + 4 <= data.len {
        data[i] = data[i] ^ m0;
        data[i + 1] = data[i + 1] ^ m1;
        data[i + 2] = data[i + 2] ^ m2;
        data[i + 3] = data[i + 3] ^ m3;
        i += 4;
    }
    while i < data.len {
        data[i] = data[i] ^ mask_byte(m0, m1, m2, m3, (at + i) & 3);
        i += 1;
    }
}

// A client's masking key. The RFC wants it unpredictable; a xorshift over a
// seed that started from the clock is enough for a client, and it keeps the
// library free of an RNG dependency.
fn next_mask(seed: u64&) -> u32 {
    if seed == 0 { seed = 0x9e3779b97f4a7c15; }
    seed = seed ^ (seed << 13);
    seed = seed ^ (seed >> 7);
    seed = seed ^ (seed << 17);
    return (seed & 0xffffffff) as u32;
}

// Total bytes of a frame with this payload length and masking.
fn frame_head_len(len: i64, masked: bool) -> i64 {
    // A negative length is a caller bug; 0 is the only safe encoding
    // (casting it to u8 would wrap into a non-minimal length form).
    let len = if len < 0 { 0 } else { len };
    var n: i64 = 2;
    if len >= 126 { n = if len <= 0xffff { 4 } else { 10 }; }
    if masked { n += 4; }
    return n;
}

// The same header into a bounded writer, so a session can queue several
// replies in one buffer and write them with a single send.
fn put_frame_head(o: Out&, opcode: u8, fin: bool, len: i64, mask: u32, masked: bool) {
    // A negative length is a caller bug; 0 is the only safe encoding
    // (casting it to u8 would wrap into a non-minimal length form).
    let len = if len < 0 { 0 } else { len };
    var h: u8[14] = [0; 14];
    var at: i64 = 0;
    var b0 = opcode & 0x0f;
    if fin { b0 |= FIN; }
    var mb: u8 = 0;
    if masked { mb = MASK_BIT; }
    h[0] = b0;
    if len < 126 {
        h[1] = mb | (len as u8);
        at = 2;
    } else if len <= 0xffff {
        h[1] = mb | 126;
        h[2] = ((len >> 8) & 0xff) as u8;
        h[3] = (len & 0xff) as u8;
        at = 4;
    } else {
        h[1] = mb | 127;
        var sh: i64 = 56;
        var i: i64 = 2;
        while sh >= 0 {
            h[i] = ((len >> sh) & 0xff) as u8;
            i += 1;
            sh -= 8;
        }
        at = 10;
    }
    if masked {
        h[at] = (mask & 0xff) as u8;
        h[at + 1] = ((mask >> 8) & 0xff) as u8;
        h[at + 2] = ((mask >> 16) & 0xff) as u8;
        h[at + 3] = ((mask >> 24) & 0xff) as u8;
        at += 4;
    }
    put(o, h[..at]);
}
