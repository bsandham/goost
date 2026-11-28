// SHA-1 (FIPS 180-4), needed by the WebSocket handshake and nothing else.
//
// Beast gets this from Boost's own SHA-1 or OpenSSL; Goose's standard library
// has no hash, so this is the one piece of cryptography the library carries.
// It is the full algorithm, not a shortcut: the handshake is the only caller,
// and a wrong digest is a protocol failure.
namespace beast;

struct Sha1 {
    h: u32[5],
    len: i64,        // bytes fed so far
    used: i64,       // bytes waiting in buf
    buf: u8[64],
}

fn sha1_rotl(x: u32, n: u32) -> u32 {
    if n == 0 { return x; }
    return (x << n) | (x >> (32 - n));
}

fn sha1_init(s: Sha1&) {
    s.h[0] = 0x67452301;
    s.h[1] = 0xefcdab89;
    s.h[2] = 0x98badcfe;
    s.h[3] = 0x10325476;
    s.h[4] = 0xc3d2e1f0;
    s.len = 0;
    s.used = 0;
}

// One 64-byte block, big-endian words.
fn sha1_block(s: Sha1&, blk: const u8[:]) {
    var w: u32[80] = [0; 80];
    for i in 16 {
        let j = i * 4;
        w[i] = ((blk[j] as u32) << 24) | ((blk[j + 1] as u32) << 16) |
               ((blk[j + 2] as u32) << 8) | (blk[j + 3] as u32);
    }
    var i: i64 = 16;
    loop {
        guard i < 80 else { break; }
        w[i] = sha1_rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        i += 1;
    }
    var a = s.h[0];
    var b = s.h[1];
    var c = s.h[2];
    var d = s.h[3];
    var e = s.h[4];
    i = 0;
    loop {
        guard i < 80 else { break; }
        var f: u32;
        var k: u32;
        if i < 20 {
            f = (b & c) | ((~b) & d);
            k = 0x5a827999;
        } else if i < 40 {
            f = b ^ c ^ d;
            k = 0x6ed9eba1;
        } else if i < 60 {
            f = (b & c) | (b & d) | (c & d);
            k = 0x8f1bbcdc;
        } else {
            f = b ^ c ^ d;
            k = 0xca62c1d6;
        }
        let t = sha1_rotl(a, 5) + f + e + k + w[i];
        e = d;
        d = c;
        c = sha1_rotl(b, 30);
        b = a;
        a = t;
        i += 1;
    }
    s.h[0] += a;
    s.h[1] += b;
    s.h[2] += c;
    s.h[3] += d;
    s.h[4] += e;
}

fn sha1_update(s: Sha1&, data: const u8[:]) {
    s.len += data.len;
    var at: i64 = 0;
    // Top up a partly filled block first.
    while s.used > 0 && at < data.len {
        s.buf[s.used] = data[at];
        s.used += 1;
        at += 1;
        if s.used == 64 {
            sha1_block(s, s.buf[..]);
            s.used = 0;
        }
    }
    // Whole blocks straight from the caller's memory: no copy.
    while at + 64 <= data.len {
        sha1_block(s, data[at..at + 64]);
        at += 64;
    }
    while at < data.len {
        s.buf[s.used] = data[at];
        s.used += 1;
        at += 1;
    }
}

// Length padding: 0x80, zeros, then the bit count as a big-endian u64.
fn sha1_final(s: Sha1&, out: u8[>..]&) {
    let bits = s.len * 8;
    var tail: u8[72] = [0; 72];
    tail[0] = 0x80;
    // 0x80 plus zeros to the next 56-byte boundary, then the length.
    let padlen = if s.used < 56 { 56 - s.used } else { 120 - s.used };
    var j: i64 = 0;
    while j < 8 {
        tail[padlen + j] = ((bits >> (56 - j * 8)) & 0xff) as u8;
        j += 1;
    }
    let total = padlen + 8;
    // Feed the padding straight into the block buffer; sha1_update would
    // count these bytes in s.len again.
    var at: i64 = 0;
    while at < total {
        s.buf[s.used] = tail[at];
        s.used += 1;
        at += 1;
        if s.used == 64 {
            sha1_block(s, s.buf[..]);
            s.used = 0;
        }
    }
    for i in 5 {
        out.push(((s.h[i] >> 24) & 0xff) as u8);
        out.push(((s.h[i] >> 16) & 0xff) as u8);
        out.push(((s.h[i] >> 8) & 0xff) as u8);
        out.push((s.h[i] & 0xff) as u8);
    }
}

// Convenience: the 20-byte digest of `data`.
fn sha1(data: const u8[:], out: u8[>..]&) {
    var s = Sha1 { .. };
    sha1_init(s);
    sha1_update(s, data);
    sha1_final(s, out);
}
