// post/defer ordering, run_one, and a full client/server exchange inside one
// process and one context: connect_async -> accept -> read -> write -> read.
import goost from "../../..";
import goost.io;
import goost.net;

fn main() {
    var ctx = asio::Context { .. };
    assert(asio::init(ctx) == asio::Err.Ok);

    // --- post / defer / run_one ------------------------------------------
    // Contract: post and post_defer queue in FIFO order on the same queue;
    // Defer is only a distinct Op tag, not a later delivery — drive drains
    // the queue before polling the kernel (see io.goose).
    asio::post(ctx, 10);
    asio::post_defer(ctx, 11);
    var got: i64[>..] = [];
    let one = ctx.run_one() { ev => got.push(ev.tag) };
    assert(one == 1);
    assert(got.len == 1 && got[0] == 10);
    let rest = ctx.poll() { ev => got.push(ev.tag) };
    assert(rest == 1);
    assert(got.len == 2 && got[1] == 11);
    assert((ctx.run() { ev => assert(false) }) == 0);

    // --- a loopback connection -------------------------------------------
    var acc = asio::Acceptor { .. };
    assert(asio::listen(acc, asio::make_endpoint(0x7f000001, 0), 16) == asio::Err.Ok);
    let ep, have_ep = asio::local_endpoint(acc);
    assert(have_ep);
    assert(ep.port != 0);

    var client = asio::Socket { .. };
    var server_side = asio::Socket { .. };
    var cbuf: u8[64] = [0; 64];
    var sbuf: u8[64] = [0; 64];

    assert(asio::connect_async(ctx, client, ep, asio::TAG_CONNECT) == asio::Err.Ok);
    assert(asio::async_accept(ctx, acc, asio::TAG_ACCEPT) == asio::Err.Ok);

    ctx.run() { ev =>
        match ev.op {
            Connect => {
                assert(ev.err == asio::Err.Ok);
                assert(asio::async_write(ctx, client, "half-", asio::TAG_WRITE) == asio::Err.Ok);
            },
            Accept => {
                assert(ev.err == asio::Err.Ok);
                server_side = asio::socket_from_fd(ev.n);
                assert(asio::async_read(ctx, server_side, sbuf[..8], 100) == asio::Err.Ok);
            },
            Read => {
                if ev.tag == 100 {
                    // async_read waited for the whole 8 bytes: "half-one".
                    assert(ev.n == 8);
                    assert(sbuf[0..8] == "half-one"[..]);
                    assert(asio::async_write(ctx, server_side, sbuf[..8], 101) == asio::Err.Ok);
                } else {
                    assert(ev.tag == 102);
                    assert(ev.err == asio::Err.Ok);
                    assert(ev.n == 8);
                    assert(cbuf[0..8] == "half-one"[..]);
                    asio::close(ctx, client);
                    asio::close(ctx, server_side);
                    asio::stop(ctx);
                }
            },
            Write => {
                if ev.tag == asio::TAG_WRITE {
                    // Send the second half; the server's async_read has to
                    // wait for both pieces.
                    assert(asio::async_write(ctx, client, "one", 103) == asio::Err.Ok);
                } else if ev.tag == 101 {
                    assert(ev.err == asio::Err.Ok);
                    assert(asio::async_read(ctx, client, cbuf[..8], 102) == asio::Err.Ok);
                }
            },
            _ => {},
        }
    };
    asio::close(acc);
    print("io ok");
}
