// A TCP echo server: one session per connection, one epoll loop per thread.
//
// Usage:  echo_server [port] [threads] [seconds]
//
//   port     TCP port to listen on (default 9100)
//   threads  reactor threads (default 1); more than one binds the port with
//            SO_REUSEPORT, so the kernel spreads new connections across
//            threads — the Goost equivalent of asio's thread pool, without
//            a strand or a mutex anywhere
//   seconds  run time, 0 for ever (default 0)
//
// A session's state machine is a function of its slot in `sessions`, and
// the slot index is the completion tag. That is the Goost answer to
// asio's shared_ptr<Session>: the table is caller-owned, a slot is reused
// from a free list, and no reference count is touched on the hot path.
import goost from "..";
import goost.io;
import goost.net;

let BUF: i64 = 32768;

struct Session {
    used: bool = false,
    sock: goost::Socket,
    buf: u8[BUF],
}

struct Stats {
    accepted: i64 = 0,
    requests: i64 = 0,
    bytes: i64 = 0,
}

fn session_close(ctx: goost::Context&, sessions: Session[>..]&, free: i32[>..<]&, idx: i64) {
    if !sessions[idx].used { return; }
    goost::close(ctx, sessions[idx].sock);
    sessions[idx].used = false;
    free.push(idx as i32);
}

fn serve(port: u16, share_port: bool, seconds: i64) {
    var ctx = goost::Context { .. };
    if goost::init(ctx) != goost::Err.Ok { abort("epoll"); }
    var acc = goost::Acceptor { .. };
    let ep = goost::make_endpoint(0x7f000001, port);
    let e = goost::listen(acc, ep, 1024, share_port);
    if e != goost::Err.Ok { abort(str("listen: ", goost::err_name(e))); }

    var sessions: Session[>..] = [];
    var free: i32[>..<] = [];
    var stats = Stats { .. };

    if seconds > 0 {
        var t = goost::make_timer(ctx);
        goost::expires_after(t, seconds * 1000);
        goost::async_wait(ctx, t, goost::TAG_TIMER);
    }

    goost::async_accept(ctx, acc, goost::TAG_ACCEPT);
    ctx.run() { ev =>
        match ev.op {
            Accept => {
                if ev.err != goost::Err.Ok {
                    if ev.err != goost::Err.Aborted { goost::async_accept(ctx, acc, goost::TAG_ACCEPT); }
                } else {
                    var idx: i64;
                    if free.len > 0 {
                        idx = free.pop() as i64;
                        sessions[idx].sock = goost::socket_from_fd(ev.n);
                    } else {
                        sessions.push(Session { .. });
                        idx = sessions.len - 1;
                        sessions[idx].sock = goost::socket_from_fd(ev.n);
                    }
                    sessions[idx].used = true;
                    stats.accepted += 1;
                    goost::no_delay(sessions[idx].sock, true);
                    goost::async_read_some(ctx, sessions[idx].sock, sessions[idx].buf[..], idx);
                    goost::async_accept(ctx, acc, goost::TAG_ACCEPT);
                }
            },
            Read => {
                let idx = ev.tag;
                guard sessions[idx].used;
                if ev.err != goost::Err.Ok {
                    session_close(ctx, sessions, free, idx);
                } else {
                    stats.requests += 1;
                    stats.bytes += ev.n;
                    goost::async_write(ctx, sessions[idx].sock, sessions[idx].buf[..ev.n], idx);
                }
            },
            Write => {
                let idx = ev.tag;
                guard sessions[idx].used;
                if ev.err != goost::Err.Ok {
                    session_close(ctx, sessions, free, idx);
                } else {
                    goost::async_read_some(ctx, sessions[idx].sock, sessions[idx].buf[..], idx);
                }
            },
            Timer => {
                goost::stop(ctx);
            },
            _ => {},
        }
    };
    goost::close(ctx, acc);
    print("goost echo port=", port, " accepted=", stats.accepted, " requests=", stats.requests,
          " bytes=", stats.bytes, " sessions=", sessions.len);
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
    let port = arg_or(1, 9100) as u16;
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
