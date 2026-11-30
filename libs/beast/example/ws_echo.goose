// A WebSocket echo server: the Beast websocket example, in Goose.
//
// Usage:  ws_echo [port] [threads] [seconds]
//
// A session is a slot; the slot index is the tag. The state machine is
//
//     read -> handshake (once) -> frames -> write -> read
//
// and the frame loop queues the replies for every complete frame in the read
// buffer before writing once, so a client that pipelines N frames costs one
// send, not N. Fragmentation is echoed per fragment: a continuation frame is
// sent back with the opcode and FIN bit it arrived with, which reassembles to
// the same message at the client.
import goost from "../../..";
import goost.asio;
import goost.beast;
import os;

let BUF: i64 = 4096;
let WBUF: i64 = 8192;
let ST_READ: u8 = 0;
let ST_WRITE: u8 = 1;

struct Session {
    live: bool = false,
    sock: asio::Socket,
    state: u8 = ST_READ,
    closing: bool = false,
    open: bool = false,          // handshake finished
    in_len: i64 = 0,
    out_len: i64 = 0,
    frames: i64 = 0,
    buf: u8[BUF],
    wbuf: u8[WBUF],
}

struct Stats {
    accepted: i64 = 0,
    frames: i64 = 0,
    bytes: i64 = 0,
}

fn compact(ss: Session[>..]&, idx: i64, from: i64) {
    let n = ss[idx].in_len - from;
    var i: i64 = 0;
    while i < n {
        ss[idx].buf[i] = ss[idx].buf[from + i];
        i += 1;
    }
    ss[idx].in_len = n;
}

fn close_session(ctx: asio::Context&, ss: Session[>..]&, free: i32[>..<]&, idx: i64) {
    if !ss[idx].live { return; }
    asio::close(ctx, ss[idx].sock);
    ss[idx].live = false;
    ss[idx].state = ST_READ;
    ss[idx].open = false;
    ss[idx].closing = false;
    ss[idx].in_len = 0;
    free.push(idx as i32);
}

fn start_write(ctx: asio::Context&, ss: Session[>..]&, st: Stats&, idx: i64) {
    if ss[idx].out_len == 0 { return; }
    ss[idx].state = ST_WRITE;
    st.bytes += ss[idx].out_len;
    asio::async_write(ctx, ss[idx].sock, ss[idx].wbuf[..ss[idx].out_len], idx);
}

// Reply to every complete frame in the buffer. One or more replies are
// queued; the caller writes them.
fn pump_frames(ctx: asio::Context&, ss: Session[>..]&, st: Stats&, idx: i64) -> i64 {
    var o = beast::out(ss[idx].wbuf[..]);
    ss[idx].out_len = 0;
    loop {
        let avail = ss[idx].in_len;
        if avail < 2 { break; }
        let fh, res = beast::parse_frame_head(ss[idx].buf[..avail]);
        if res == beast::Parse.Bad {
            beast::put_frame_head(o, beast::OP_CLOSE, true, 2, 0, false);
            beast::put(o, "\x03\xea");
            ss[idx].closing = true;
            ss[idx].in_len = 0;
            break;
        }
        if res == beast::Parse.NeedMore { break; }
        let total = beast::frame_len(fh);
        if total > avail {
            if total > BUF {
                beast::put_frame_head(o, beast::OP_CLOSE, true, 2, 0, false);
                beast::put(o, "\x03\xf1");
                ss[idx].closing = true;
                ss[idx].in_len = 0;
            }
            break;
        }
        if !fh.masked {
            // A client must mask; RFC 6455 §5.1.
            beast::put_frame_head(o, beast::OP_CLOSE, true, 2, 0, false);
            beast::put(o, "\x03\xea");
            ss[idx].closing = true;
            ss[idx].in_len = 0;
            break;
        }
        let p_at = fh.head_len;
        beast::unmask(ss[idx].buf[p_at..p_at + fh.len], fh.mask, 0);
        // Room for the header and the echoed payload?
        if o.at + 14 + fh.len > ss[idx].wbuf.len { break; }
        let op = fh.opcode;
        if op == beast::OP_CLOSE {
            beast::put_frame_head(o, beast::OP_CLOSE, true, fh.len, 0, false);
            beast::put(o, ss[idx].buf[p_at..p_at + fh.len]);
            ss[idx].closing = true;
        } else if op == beast::OP_PING {
            beast::put_frame_head(o, beast::OP_PONG, true, fh.len, 0, false);
            beast::put(o, ss[idx].buf[p_at..p_at + fh.len]);
        } else if op == beast::OP_PONG {
            // Nothing to answer.
        } else {
            beast::put_frame_head(o, op, fh.fin, fh.len, 0, false);
            beast::put(o, ss[idx].buf[p_at..p_at + fh.len]);
            ss[idx].frames += 1;
            st.frames += 1;
        }
        st.bytes += fh.len;
        compact(ss, idx, total);
    }
    ss[idx].out_len = o.at;
    return o.at;
}

// Answer the handshake if it has arrived. Returns 1 when a write started,
// 0 when more input is needed, -1 when the session was closed.
fn try_handshake(ctx: asio::Context&, ss: Session[>..]&, free: i32[>..<]&, idx: i64) -> i64 {
    let avail = ss[idx].in_len;
    if avail == 0 { return 0; }
    let req, res = beast::parse_request_head(ss[idx].buf[..avail]);
    if res == beast::Parse.NeedMore && avail < BUF { return 0; }
    if res != beast::Parse.Ok || !beast::is_handshake(req, ss[idx].buf[..avail]) {
        if res == beast::Parse.BadFraming {
            print("ws rejected framing: ", beast::framing_error_text(req.framing_error));
            flush_stdout();
        }
        var o = beast::out(ss[idx].wbuf[..]);
        let status: u16 = if res == beast::Parse.HeaderTooLarge || res == beast::Parse.NeedMore { 431 } else { 400 };
        beast::put_status(o, status);
        beast::put_field_int(o, "Content-Length", 0);
        beast::put_field(o, "Connection", "close");
        beast::put(o, "\r\n");
        ss[idx].out_len = o.at;
        ss[idx].closing = true;
        ss[idx].in_len = 0;
        ss[idx].state = ST_WRITE;
        asio::async_write(ctx, ss[idx].sock, ss[idx].wbuf[..ss[idx].out_len], idx);
        return 1;
    }
    let key = beast::handshake_key(req, ss[idx].buf[..avail]);
    var o = beast::out(ss[idx].wbuf[..]);
    var a: u8[>..] = [];
    beast::accept_key(key, a);
    beast::put(o, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ");
    beast::put(o, a[..]);
    beast::put(o, "\r\n\r\n");
    ss[idx].open = true;
    ss[idx].out_len = o.at;
    compact(ss, idx, req.head_len);
    ss[idx].state = ST_WRITE;
    asio::async_write(ctx, ss[idx].sock, ss[idx].wbuf[..ss[idx].out_len], idx);
    return 1;
}

fn serve(port: u16, share_port: bool, seconds: i64) {
    var ctx = asio::Context { .. };
    if asio::init(ctx) != asio::Err.Ok { abort("epoll"); }
    var acc = asio::Acceptor { .. };
    let e = asio::listen(acc, asio::make_endpoint(0x7f000001, port), 1024, share_port);
    if e != asio::Err.Ok { abort(str("listen: ", asio::err_name(e))); }

    var ss: Session[>..] = [];
    var free: i32[>..<] = [];
    var st = Stats { .. };

    if seconds > 0 {
        var t = asio::make_timer(ctx);
        asio::expires_after(t, seconds * 1000);
        asio::async_wait(ctx, t, asio::TAG_TIMER);
    }

    asio::async_accept(ctx, acc, asio::TAG_ACCEPT);
    ctx.run() { ev =>
        match ev.op {
            Accept => {
                if ev.err != asio::Err.Ok {
                    if ev.err != asio::Err.Aborted { asio::async_accept(ctx, acc, asio::TAG_ACCEPT); }
                } else {
                    var idx: i64;
                    if free.len > 0 {
                        idx = free.pop() as i64;
                    } else {
                        ss.push(Session { .. });
                        idx = ss.len - 1;
                    }
                    ss[idx].sock = asio::socket_from_fd(ev.n);
                    ss[idx].live = true;
                    ss[idx].open = false;
                    ss[idx].state = ST_READ;
                    ss[idx].in_len = 0;
                    st.accepted += 1;
                    asio::no_delay(ss[idx].sock, true);
                    asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[..], idx);
                    asio::async_accept(ctx, acc, asio::TAG_ACCEPT);
                }
            },
            Read => {
                let idx = ev.tag;
                guard ss[idx].live;
                if ev.err != asio::Err.Ok {
                    close_session(ctx, ss, free, idx);
                } else {
                    ss[idx].in_len += ev.n;
                    if !ss[idx].open {
                        let r = try_handshake(ctx, ss, free, idx);
                        if r == 0 {
                            asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[ss[idx].in_len..], idx);
                        }
                    } else {
                        let n = pump_frames(ctx, ss, st, idx);
                        if n > 0 {
                            start_write(ctx, ss, st, idx);
                        } else {
                            asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[ss[idx].in_len..], idx);
                        }
                    }
                }
            },
            Write => {
                let idx = ev.tag;
                guard ss[idx].live;
                if ev.err != asio::Err.Ok || ss[idx].closing {
                    close_session(ctx, ss, free, idx);
                } else {
                    ss[idx].state = ST_READ;
                    let n = pump_frames(ctx, ss, st, idx);
                    if n > 0 {
                        start_write(ctx, ss, st, idx);
                    } else {
                        asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[ss[idx].in_len..], idx);
                    }
                }
            },
            Timer => { asio::stop(ctx); },
            _ => {},
        }
    };
    asio::close(ctx, acc);
    print("goost ws port=", port, " accepted=", st.accepted, " frames=", st.frames,
          " bytes=", st.bytes, " sessions=", ss.len);
}

thread_fn serve_thread(port: u16, seconds: i64) { serve(port, true, seconds); }

fn arg_or(i: i64, fallback: i64) -> i64 {
    if arg_count() <= i { return fallback; }
    var s: u8[>..] = [];
    arg(i, s);
    var v: i64 = 0;
    var any = false;
    for ch in s {
        guard ch >= '0' && ch <= '9' else { break; }
        v = v * 10 + (ch - '0');
        any = true;
    }
    if !any { return fallback; }
    return v;
}

fn main() {
    let port = arg_or(1, 8090) as u16;
    let threads = arg_or(2, 1);
    let seconds = arg_or(3, 0);
    if threads <= 1 {
        serve(port, false, seconds);
    } else {
        var ids: i64[>..] = [];
        for i in threads { ids.push(thread_spawn(serve_thread, port, seconds)); }
        for id in ids { thread_wait(id); }
    }
}
