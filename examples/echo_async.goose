// One connection, echoed asynchronously: accept -> read -> write -> read.
//
// This is the shape of every Goost server. The state machine that an Asio
// session keeps in a shared_ptr and a set of lambdas is here a set of
// locals and a match in the run block; the compiler inlines the block into
// the reactor loop, so a completion costs a compare and a jump.
import goost from "..";
import goost.io;
import goost.net;

let BUF: i64 = 16384;

fn main() {
    var ctx = goost::Context { .. };
    if goost::init(ctx) != goost::Err.Ok { abort("epoll_create1 failed"); }

    var acc = goost::Acceptor { .. };
    let ep = goost::make_endpoint(0x7f000001, 8099);
    if goost::listen(acc, ep) != goost::Err.Ok { abort("bind failed"); }
    print("echo on ", ep);

    var conn = goost::Socket { .. };
    var buf: u8[BUF] = [0; BUF];
    var have: i64 = 0;

    goost::async_accept(ctx, acc, goost::TAG_ACCEPT);
    ctx.run() { ev =>
        match ev.op {
            Accept => {
                if ev.err != goost::Err.Ok { abort(str("accept: ", goost::err_name(ev.err))); }
                conn = goost::socket_from_fd(ev.n);
                goost::no_delay(conn, true);
                print("accepted ", conn);
                goost::async_read_some(ctx, conn, buf[..], goost::TAG_READ);
            },
            Read => {
                if ev.err == goost::Err.Eof {
                    print("peer closed");
                    goost::close(conn);
                    goost::stop(ctx);
                } else if ev.err != goost::Err.Ok {
                    print("read: ", goost::err_name(ev.err));
                    goost::close(conn);
                    goost::stop(ctx);
                } else {
                    have = ev.n;
                    goost::async_write(ctx, conn, buf[..have], goost::TAG_WRITE);
                }
            },
            Write => {
                if ev.err != goost::Err.Ok {
                    print("write: ", goost::err_name(ev.err));
                    goost::close(conn);
                    goost::stop(ctx);
                } else {
                    goost::async_read_some(ctx, conn, buf[..], goost::TAG_READ);
                }
            },
            _ => {},
        }
    };
    goost::close(conn);
    goost::close(acc);
    print("server done");
}
