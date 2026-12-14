// SHA-1: the FIPS 180-4 vectors directly, plus streaming splits at the
// block boundary. Until now the only coverage was indirect, through the
// WebSocket accept key in test_websocket.goose.
import goost from "../../..";
import goost.beast;

fn hex_digit(n: u8) -> u8 {
    if n < 10 { return '0' + n; }
    return 'a' + n - 10;
}

fn check_digest(digest: const u8[:], want: const u8[:]) {
    assert(digest.len == 20);
    assert(want.len == 40);
    for i in 20 {
        assert(hex_digit(digest[i] >> 4) == want[2 * i]);
        assert(hex_digit(digest[i] & 0x0f) == want[2 * i + 1]);
    }
}

fn check(data: const u8[:], want: const u8[:]) {
    var digest: u8[>..] = [];
    beast::sha1(data, digest);
    check_digest(digest[..], want);
}

// The same input fed in two pieces must digest identically to one shot:
// splits at 55/56 straddle the padding boundary, 63/64/65 the block
// boundary, so sha1_update's partial-block top-up path is exercised.
fn check_split(data: const u8[:], split: i64) {
    var want: u8[>..] = [];
    beast::sha1(data, want);
    var s = beast::Sha1 { .. };
    beast::sha1_init(s);
    beast::sha1_update(s, data[..split]);
    beast::sha1_update(s, data[split..]);
    var digest: u8[>..] = [];
    beast::sha1_final(s, digest);
    assert(digest[..] == want[..]);
}

fn main() {
    // FIPS 180-4 example vectors.
    check("", "da39a3ee5e6b4b0d3255bfef95601890afd80709");
    check("abc", "a9993e364706816aba3e25717850c26c9cd0d89d");
    check("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "84983e441c3bd26ebaae4aa1f95129e5e54670f1");

    // One full 64-byte block of 'a'.
    var block: u8[64] = [0; 64];
    for i in 64 { block[i] = 'a'; }
    check(block[..], "0098ba824b5c16427bd7a1122a5a442a25ec644d");

    // A million 'a's, streamed a thousand at a time.
    var chunk: u8[1000] = [0; 1000];
    for i in 1000 { chunk[i] = 'a'; }
    var s = beast::Sha1 { .. };
    beast::sha1_init(s);
    for i in 1000 { beast::sha1_update(s, chunk[..]); }
    var digest: u8[>..] = [];
    beast::sha1_final(s, digest);
    check_digest(digest[..], "34aa973cd4c4daa4f61eeb2bdbad27316534016f");

    // Streaming splits around the padding and block boundaries, on a
    // patterned input longer than two blocks.
    var data: u8[200] = [0; 200];
    for i in 200 { data[i] = (i * 37 + 11) as u8; }
    check_split(data[..], 55);
    check_split(data[..], 56);
    check_split(data[..], 63);
    check_split(data[..], 64);
    check_split(data[..], 65);

    // Byte at a time: every update tops up a partial block.
    let msg = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    var slow = beast::Sha1 { .. };
    beast::sha1_init(slow);
    for i in 56 { beast::sha1_update(slow, msg[i..i + 1]); }
    var slow_digest: u8[>..] = [];
    beast::sha1_final(slow, slow_digest);
    check_digest(slow_digest[..],
                 "84983e441c3bd26ebaae4aa1f95129e5e54670f1");

    print("sha1 ok");
}
