// One connection, echoed asynchronously: accept -> read -> write -> read.
//
// This is the shape of every Goost server. The state machine that an Asio
// session keeps in a shared_ptr and a set of lambdas is here a set of
// locals and a match in the run block; the compiler inlines the block into
// the reactor loop, so a completion costs a compare and a jump.
import goost from "../../..";
import goost.asio;

let BUF: i64 = 16384;

fn main() {
    var ctx = asio::Context { .. };
    if asio::init(ctx) != asio::Err.Ok { abort("epoll_create1 failed"); }

    var acc = asio::Acceptor { .. };
    let ep = asio::make_endpoint(0x7f000001, 8099);
    if asio::listen(acc, ep) != asio::Err.Ok { abort("bind failed"); }
    print("echo on ", ep);

    var conn = asio::Socket { .. };
    var buf: u8[BUF] = [0; BUF];
    var have: i64 = 0;

    asio::async_accept(ctx, acc, asio::TAG_ACCEPT);
    ctx.run() { ev =>
        match ev.op {
            Accept => {
                if ev.err != asio::Err.Ok { abort(str("accept: ", asio::err_name(ev.err))); }
                conn = asio::socket_from_fd(ev.n);
                asio::no_delay(conn, true);
                print("accepted ", conn);
                asio::async_read_some(ctx, conn, buf[..], asio::TAG_READ);
            },
            Read => {
                if ev.err == asio::Err.Eof {
                    print("peer closed");
                    asio::close(conn);
                    asio::stop(ctx);
                } else if ev.err != asio::Err.Ok {
                    print("read: ", asio::err_name(ev.err));
                    asio::close(conn);
                    asio::stop(ctx);
                } else {
                    have = ev.n;
                    asio::async_write(ctx, conn, buf[..have], asio::TAG_WRITE);
                }
            },
            Write => {
                if ev.err != asio::Err.Ok {
                    print("write: ", asio::err_name(ev.err));
                    asio::close(conn);
                    asio::stop(ctx);
                } else {
                    asio::async_read_some(ctx, conn, buf[..], asio::TAG_READ);
                }
            },
            _ => {},
        }
    };
    asio::close(conn);
    asio::close(acc);
    print("server done");
}
