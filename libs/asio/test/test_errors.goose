// Cancellation and error reporting: a pending read reports Aborted when the
// socket is closed through the context, a peer that shuts down reports Eof,
// and connecting to a closed port reports Refused.
import goost from "../../..";
import goost.io;
import goost.net;

fn main() {
    var ctx = asio::Context { .. };
    assert(asio::init(ctx) == asio::Err.Ok);

    var acc = asio::Acceptor { .. };
    assert(asio::listen(acc, asio::make_endpoint(0x7f000001, 0), 8) == asio::Err.Ok);
    let ep, have_ep = asio::local_endpoint(acc);
    assert(have_ep);

    // --- closing a socket through the context aborts its pending read -----
    var s = asio::Socket { .. };
    assert(asio::connect(s, ep) == asio::Err.Ok);
    var peer = asio::Socket { .. };
    assert(asio::accept_blocking(acc, peer) == asio::Err.Ok);

    var buf: u8[16] = [0; 16];
    assert(asio::async_read_some(ctx, s, buf[..], 1) == asio::Err.Ok);
    var got_abort = false;
    asio::close(ctx, s);   // cancel_fd + close: the read is delivered as Aborted
    let n = ctx.run() { ev =>
        assert(ev.op == asio::Op.Read);
        assert(ev.err == asio::Err.Aborted);
        got_abort = true;
    };
    assert(n == 1 && got_abort);

    // --- a peer that shuts down gives Eof (with the bytes read so far) ----
    var c2 = asio::Socket { .. };
    assert(asio::connect(c2, ep) == asio::Err.Ok);
    var peer2 = asio::Socket { .. };
    assert(asio::accept_blocking(acc, peer2) == asio::Err.Ok);
    assert(asio::write_all_blocking(c2, "bye") == 3);
    asio::shutdown_both(c2);
    var expect = 0;
    while expect < 3 {
        expect += asio::read_some_blocking(peer2, buf[..3]);
    }
    assert(asio::async_read_some(ctx, peer2, buf[..], 2) == asio::Err.Ok);
    var got_eof = false;
    ctx.run() { ev =>
        if ev.tag == 2 {
            assert(ev.err == asio::Err.Eof);
            assert(ev.n == 0);
            got_eof = true;
        }
    };
    assert(got_eof);
    asio::close(ctx, peer2);
    asio::close(c2);
    asio::close(ctx, peer);
    asio::close(acc);

    // --- connecting to a port nobody listens on is refused ----------------
    // A host that drops the SYN instead of resetting it reports ETIMEDOUT
    // rather than ECONNREFUSED; both mean "nothing is listening". The async
    // form below accepts the same pair.
    var dead = asio::Socket { .. };
    let dead_err = asio::connect(dead, asio::make_endpoint(0x7f000001, 1));
    assert(dead_err == asio::Err.Refused || dead_err == asio::Err.TimedOut);
    assert(!asio::is_open(dead));

    // --- the async form reports the same error ---------------------------
    var dead2 = asio::Socket { .. };
    assert(asio::connect_async(ctx, dead2, asio::make_endpoint(0x7f000001, 1), 3) == asio::Err.Ok);
    var refused = false;
    ctx.run() { ev =>
        assert(ev.op == asio::Op.Connect);
        refused = ev.err == asio::Err.Refused || ev.err == asio::Err.TimedOut;
        asio::close(ctx, dead2);
    };
    assert(refused);

    print("errors ok");
}
