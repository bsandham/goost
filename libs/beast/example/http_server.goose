// An HTTP/1.1 keep-alive server: the Beast example server, in Goose.
//
// Usage:  http_server [port] [threads] [seconds]
//
// Every connection is a session slot; the slot index is the completion tag.
// The session's state machine is
//
//     read -> parse head -> (body) -> write -> read
//
// with pipelined requests handled by looping over whatever is left in the
// read buffer after each response, so a client that sends N requests in one
// write gets N responses without N more reads. The response body echoes the
// request target, which is the work the C++ comparison server does too.
import goost from "../../..";
import goost.asio;
import goost.beast;
import os;

let BUF: i64 = 4096;        // request bytes held per session
let WBUF: i64 = 1024;       // response head + echoed target
let BODY: i64 = 2048;       // decoded chunked request body
let ST_READ: u8 = 0;
let ST_WRITE: u8 = 1;

struct Session {
    live: bool = false,
    sock: asio::Socket,
    state: u8 = ST_READ,
    closing: bool = false,
    in_len: i64 = 0,
    out_len: i64 = 0,
    chunking: bool = false,
    chunk_head_len: i64 = 0,
    chunk_keep_alive: bool = false,
    body_len: i64 = 0,
    chk: beast::Chunked,
    buf: u8[BUF],
    body: u8[BODY],
    wbuf: u8[WBUF],
}

struct Stats {
    accepted: i64 = 0,
    requests: i64 = 0,
    bytes_in: i64 = 0,
    bytes_out: i64 = 0,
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

// Drop `used` consumed chunk bytes after a retained request head, keeping
// the head itself so resumption does not re-parse leftover chunks as a head.
fn compact_chunks(ss: Session[>..]&, idx: i64, head: i64, used: i64) {
    let n = ss[idx].in_len - head - used;
    var i: i64 = 0;
    while i < n {
        ss[idx].buf[head + i] = ss[idx].buf[head + used + i];
        i += 1;
    }
    ss[idx].in_len = head + n;
}

fn close_session(ctx: asio::Context&, ss: Session[>..]&, free: i32[>..<]&, idx: i64) {
    if !ss[idx].live { return; }
    asio::close(ctx, ss[idx].sock);
    ss[idx].live = false;
    ss[idx].state = ST_READ;
    ss[idx].in_len = 0;
    ss[idx].chunking = false;
    ss[idx].chunk_head_len = 0;
    ss[idx].closing = false;
    free.push(idx as i32);
}

// Serialize a response into the session's write buffer and start writing it.
fn respond(ctx: asio::Context&, ss: Session[>..]&, st: Stats&, idx: i64, status: u16,
           body: const u8[:], keep: bool) {
    var o = beast::out(ss[idx].wbuf[..]);
    beast::put_status(o, status);
    beast::put_field_int(o, "Content-Length", body.len);
    beast::put_field(o, "Content-Type", "text/plain");
    beast::put_field(o, "Connection", beast::connection_text(keep));
    beast::put(o, "\r\n");
    beast::put(o, body);
    var keep_alive = keep;
    if o.overflow {
        // The head already promises body.len bytes the buffer could not
        // hold; sending o.at bytes would leave the client waiting for the
        // rest. Answer a small 413 that fits instead, and close.
        o = beast::out(ss[idx].wbuf[..]);
        beast::put_status(o, 413);
        beast::put_field_int(o, "Content-Length", 18);
        beast::put_field(o, "Content-Type", "text/plain");
        beast::put_field(o, "Connection", "close");
        beast::put(o, "\r\n");
        beast::put(o, "response too large");
        keep_alive = false;
    }
    ss[idx].out_len = o.at;
    ss[idx].state = ST_WRITE;
    ss[idx].closing = !keep_alive;
    st.bytes_out += o.at;
    asio::async_write(ctx, ss[idx].sock, ss[idx].wbuf[..ss[idx].out_len], idx);
}

// Try to answer one request from the bytes already in the session's buffer.
// Returns 1 when a write started, 0 when more input is needed, -1 when the
// session was closed.
fn try_request(ctx: asio::Context&, ss: Session[>..]&, free: i32[>..<]&, st: Stats&, idx: i64) -> i64 {
    let avail = ss[idx].in_len;
    if avail == 0 { return 0; }
    if ss[idx].chunking {
        // Resuming a chunked body: the head is retained in the buffer and
        // must not be re-parsed; feed only the bytes after it to the decoder.
        let head = ss[idx].chunk_head_len;
        let used = beast::chunked_step(ss[idx].chk, ss[idx].buf[head..avail],
                                       ss[idx].body[..], ss[idx].body_len);
        if used < 0 {
            respond(ctx, ss, st, idx, 400, "bad chunked body", false);
            ss[idx].in_len = 0;
            ss[idx].chunking = false;
            ss[idx].chunk_head_len = 0;
            return 1;
        }
        if !ss[idx].chk.done {
            if avail >= BUF && used == 0 {
                respond(ctx, ss, st, idx, 413, "request too large", false);
                ss[idx].in_len = 0;
                ss[idx].chunking = false;
                ss[idx].chunk_head_len = 0;
                return 1;
            }
            compact_chunks(ss, idx, head, used);
            return 0;
        }
        let consumed = head + used;
        st.requests += 1;
        respond(ctx, ss, st, idx, 200, ss[idx].body[..ss[idx].body_len],
                ss[idx].chunk_keep_alive);
        ss[idx].chunking = false;
        ss[idx].chunk_head_len = 0;
        compact(ss, idx, consumed);
        return 1;
    }
    let req, res = beast::parse_request_head(ss[idx].buf[..avail]);
    if res == beast::Parse.HeaderTooLarge || (res == beast::Parse.NeedMore && avail >= BUF) {
        respond(ctx, ss, st, idx, 431, "header too large", false);
        ss[idx].in_len = 0;
        return 1;
    }
    if res == beast::Parse.NeedMore {
        return 0;
    }
    if res != beast::Parse.Ok {
        if res == beast::Parse.BadFraming {
            let reason = beast::framing_error_text(req.framing_error);
            print("http rejected framing: ", reason);
            flush_stdout();
            respond(ctx, ss, st, idx, 400, reason, false);
        } else {
            respond(ctx, ss, st, idx, 400, "bad request", false);
        }
        ss[idx].in_len = 0;
        return 1;
    }
    var consumed: i64 = 0;
    if req.body_len >= 0 {
        let need = req.head_len + req.body_len;
        if avail < need {
            if avail >= BUF {
                respond(ctx, ss, st, idx, 413, "request too large", false);
                ss[idx].in_len = 0;
                return 1;
            }
            return 0;
        }
        consumed = need;
    } else if req.body_len == -2 {
        ss[idx].chk = beast::Chunked { .. };
        ss[idx].body_len = 0;
        let used = beast::chunked_step(ss[idx].chk, ss[idx].buf[req.head_len..avail],
                                       ss[idx].body[..], ss[idx].body_len);
        if used < 0 {
            respond(ctx, ss, st, idx, 400, "bad chunked body", false);
            ss[idx].in_len = 0;
            return 1;
        }
        if !ss[idx].chk.done {
            if avail >= BUF && used == 0 {
                respond(ctx, ss, st, idx, 413, "request too large", false);
                ss[idx].in_len = 0;
                return 1;
            }
            // Retain the head; drop only consumed chunk bytes and read more.
            ss[idx].chunking = true;
            ss[idx].chunk_head_len = req.head_len;
            ss[idx].chunk_keep_alive = req.keep_alive;
            compact_chunks(ss, idx, req.head_len, used);
            return 0;
        }
        consumed = req.head_len + used;
    } else {
        consumed = req.head_len;
    }
    st.requests += 1;
    if req.body_len == -2 {
        respond(ctx, ss, st, idx, 200, ss[idx].body[..ss[idx].body_len], req.keep_alive);
    } else {
        respond(ctx, ss, st, idx, 200, beast::target(req, ss[idx].buf[..avail]), req.keep_alive);
    }
    ss[idx].chunking = false;
    compact(ss, idx, consumed);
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
                    ss[idx].state = ST_READ;
                    ss[idx].in_len = 0;
                    ss[idx].chunking = false;
                    ss[idx].chunk_head_len = 0;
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
                    st.bytes_in += ev.n;
                    ss[idx].in_len += ev.n;
                    let r = try_request(ctx, ss, free, st, idx);
                    if r == 0 {
                        asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[ss[idx].in_len..], idx);
                    }
                }
            },
            Write => {
                let idx = ev.tag;
                guard ss[idx].live;
                if ev.err != asio::Err.Ok {
                    close_session(ctx, ss, free, idx);
                } else if ss[idx].closing {
                    close_session(ctx, ss, free, idx);
                } else {
                    ss[idx].state = ST_READ;
                    let r = try_request(ctx, ss, free, st, idx);
                    if r == 0 {
                        asio::async_read_some(ctx, ss[idx].sock, ss[idx].buf[ss[idx].in_len..], idx);
                    }
                }
            },
            Timer => { asio::stop(ctx); },
            _ => {},
        }
    };
    asio::close(ctx, acc);
    print("goost http port=", port, " accepted=", st.accepted, " requests=", st.requests,
          " in=", st.bytes_in, " out=", st.bytes_out, " sessions=", ss.len);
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
    let port = arg_or(1, 8080) as u16;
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
