// post/defer ordering, run_one, and a full client/server exchange inside one
// process and one context: connect_async -> accept -> read -> write -> read.
import goost from "..";
import goost.io;
import goost.net;

fn main() {
    var ctx = goost::Context { .. };
    assert(goost::init(ctx) == goost::Err.Ok);

    // --- post / defer / run_one ------------------------------------------
    goost::post(ctx, 10);
    goost::post_defer(ctx, 11);
    var got: i64[>..] = [];
    let one = ctx.run_one() { ev => got.push(ev.tag) };
    assert(one == 1);
    assert(got.len == 1 && got[0] == 10);
    let rest = ctx.poll() { ev => got.push(ev.tag) };
    assert(rest == 1);
    assert(got.len == 2 && got[1] == 11);
    assert((ctx.run() { ev => assert(false) }) == 0);

    // --- a loopback connection -------------------------------------------
    var acc = goost::Acceptor { .. };
    assert(goost::listen(acc, goost::make_endpoint(0x7f000001, 0), 16) == goost::Err.Ok);
    let ep, have_ep = goost::local_endpoint(acc);
    assert(have_ep);
    assert(ep.port != 0);

    var client = goost::Socket { .. };
    var server_side = goost::Socket { .. };
    var cbuf: u8[64] = [0; 64];
    var sbuf: u8[64] = [0; 64];

    assert(goost::connect_async(ctx, client, ep, goost::TAG_CONNECT) == goost::Err.Ok);
    assert(goost::async_accept(ctx, acc, goost::TAG_ACCEPT) == goost::Err.Ok);

    ctx.run() { ev =>
        match ev.op {
            Connect => {
                assert(ev.err == goost::Err.Ok);
                assert(goost::async_write(ctx, client, "half-", goost::TAG_WRITE) == goost::Err.Ok);
            },
            Accept => {
                assert(ev.err == goost::Err.Ok);
                server_side = goost::socket_from_fd(ev.n);
                assert(goost::async_read(ctx, server_side, sbuf[..8], 100) == goost::Err.Ok);
            },
            Read => {
                if ev.tag == 100 {
                    // async_read waited for the whole 8 bytes: "half-one".
                    assert(ev.n == 8);
                    assert(sbuf[0..8] == "half-one"[..]);
                    assert(goost::async_write(ctx, server_side, sbuf[..8], 101) == goost::Err.Ok);
                } else {
                    assert(ev.tag == 102);
                    assert(ev.err == goost::Err.Ok);
                    assert(ev.n == 8);
                    assert(cbuf[0..8] == "half-one"[..]);
                    goost::close(ctx, client);
                    goost::close(ctx, server_side);
                    goost::stop(ctx);
                }
            },
            Write => {
                if ev.tag == goost::TAG_WRITE {
                    // Send the second half; the server's async_read has to
                    // wait for both pieces.
                    assert(goost::async_write(ctx, client, "one", 103) == goost::Err.Ok);
                } else if ev.tag == 101 {
                    assert(ev.err == goost::Err.Ok);
                    assert(goost::async_read(ctx, client, cbuf[..8], 102) == goost::Err.Ok);
                }
            },
            _ => {},
        }
    };
    goost::close(acc);
    print("io ok");
}
