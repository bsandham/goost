// Micro-benchmark for the per-request and per-frame hot paths.
//
// The end-to-end servers are at the syscall floor (a raw epoll echo server and
// goost differ by under 1%), so they cannot resolve a parser or codec change.
// This measures the userspace functions directly, in nanoseconds per call, and
// `micro.py` runs many processes and bootstraps them, so a change can be judged
// against the run-to-run spread instead of against a single number.
//
// Usage: micro <mode> <ops>   modes: parse frame put compact
// One line per warm pass: "<mode>,<pass>,<ns>,<checksum>". The checksum is
// there so nothing measured can be optimised away.
import goost from "../../..";
import goost.asio;
import goost.beast;
import os;

let PASSES: i64 = 4;            // pass 0 warms; the process reports its best
let ARENA: i64 = 4096;

// A realistic keep-alive request: six fields, a query string, a body length.
let REQ: const u8[:] = "GET /a/b/c?x=1&y=2 HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nUser-Agent: micro/1.0\r\nAccept: */*\r\nAccept-Encoding: identity\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n";

fn integer(s: u8[:]) -> i64 {
    var v: i64 = 0;
    for ch in s {
        if ch >= '0' && ch <= '9' { v = v * 10 + (ch - '0'); }
    }
    return v;
}

// --- one request head, end to end ----------------------------------------
fn bench_parse(ops: i64) -> i64 {
    let buf = REQ;
    var total: i64 = 0;
    var sum: i64 = 0;
    for pass in PASSES {
        let t0 = clock_ns();
        var acc: i64 = 0;
        for i in ops {
            let req, res = beast::parse_request_head(buf);
            if res == beast::Parse.Ok {
                acc += req.head_len + beast::target(req, buf).len + req.nfields;
            }
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (total == 0 || ns < total) { total = ns; }
        sum = acc;
    }
    print("parse,warm,", total, ",", sum);
    return total;
}

// --- WebSocket frame head plus masked payload ----------------------------
fn bench_frame(ops: i64) -> i64 {
    var frame: u8[..256] = [];
    frame.resize(2 + 4 + 64, 0);
    var head_out = beast::out(frame[..]);
    beast::put_frame_head(head_out, beast::OP_TEXT, true, 64, 0x11223344, true);
    for i in 64 { frame[6 + i] = (i * 7 + 3) as u8; }
    var total: i64 = 0;
    var sum: i64 = 0;
    for pass in PASSES {
        let t0 = clock_ns();
        var acc: i64 = 0;
        for i in ops {
            let fh, res = beast::parse_frame_head(frame[..]);
            if res == beast::Parse.Ok {
                let p_at = fh.head_len;
                let payload = frame[p_at..p_at + fh.len];
                beast::unmask(payload, fh.mask, 0);
                acc += payload[0] as i64 + payload[fh.len - 1] as i64 + fh.len;
            }
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (total == 0 || ns < total) { total = ns; }
        sum = acc;
    }
    print("frame,warm,", total, ",", sum);
    return total;
}

// --- serializing a response into a bounded writer ------------------------
fn bench_put(ops: i64) -> i64 {
    var dst: u8[..1024] = [];
    dst.resize(1024, 0);
    let body: const u8[:] = "/a/b/c?x=1&y=2";
    var total: i64 = 0;
    var sum: i64 = 0;
    for pass in PASSES {
        let t0 = clock_ns();
        var acc: i64 = 0;
        for i in ops {
            var o = beast::out(dst[..]);
            beast::put_status(o, 200);
            beast::put_field_int(o, "Content-Length", body.len);
            beast::put_field(o, "Content-Type", "text/plain");
            beast::put_field(o, "Connection", beast::connection_text(true));
            beast::put(o, "\r\n");
            beast::put(o, body);
            acc += o.at;
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (total == 0 || ns < total) { total = ns; }
        sum = acc;
    }
    print("put,warm,", total, ",", sum);
    return total;
}

// --- the session buffer: compaction and framing search -------------------
fn bench_compact(ops: i64) -> i64 {
    var b = asio::FlatBuffer { .. };
    b.append("GET / HTTP/1.1\r\nHost: x\r\n\r\n");
    var total: i64 = 0;
    var sum: i64 = 0;
    for pass in PASSES {
        let t0 = clock_ns();
        var acc: i64 = 0;
        for i in ops {
            asio::consume(b, 8);                        // pretend the head was handled
            acc += asio::find(b, "\r\n");                // find the next line end
            asio::compact(b);
            b.append("01234567");                        // refill what was consumed
            acc += b.data.len;
        }
        let ns = clock_ns() - t0;
        if pass > 0 && (total == 0 || ns < total) { total = ns; }
        sum = acc;
    }
    print("compact,warm,", total, ",", sum);
    return total;
}

fn main() {
    let argv = args();
    if argv.len < 3 {
        print("usage: micro <parse|frame|put|compact> <ops>");
        return;
    }
    let mode = argv[1];
    let ops = integer(argv[2]);
    if ops <= 0 { print("ops must be positive"); return; }
    if mode == "parse" { bench_parse(ops); }
    else if mode == "frame" { bench_frame(ops); }
    else if mode == "put" { bench_put(ops); }
    else if mode == "compact" { bench_compact(ops); }
    else { print("unknown mode ", mode); }
    let _ = ARENA;
}
