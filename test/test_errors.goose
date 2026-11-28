// Cancellation and error reporting: a pending read reports Aborted when the
// socket is closed through the context, a peer that shuts down reports Eof,
// and connecting to a closed port reports Refused.
import goost from "..";
import goost.io;
import goost.net;

fn main() {
    var ctx = goost::Context { .. };
    assert(goost::init(ctx) == goost::Err.Ok);

    var acc = goost::Acceptor { .. };
    assert(goost::listen(acc, goost::make_endpoint(0x7f000001, 0), 8) == goost::Err.Ok);
    let ep, have_ep = goost::local_endpoint(acc);
    assert(have_ep);

    // --- closing a socket through the context aborts its pending read -----
    var s = goost::Socket { .. };
    assert(goost::connect(s, ep) == goost::Err.Ok);
    var peer = goost::Socket { .. };
    assert(goost::accept_blocking(acc, peer) == goost::Err.Ok);

    var buf: u8[16] = [0; 16];
    assert(goost::async_read_some(ctx, s, buf[..], 1) == goost::Err.Ok);
    var got_abort = false;
    goost::close(ctx, s);   // cancel_fd + close: the read is delivered as Aborted
    let n = ctx.run() { ev =>
        assert(ev.op == goost::Op.Read);
        assert(ev.err == goost::Err.Aborted);
        got_abort = true;
    };
    assert(n == 1 && got_abort);

    // --- a peer that shuts down gives Eof (with the bytes read so far) ----
    var c2 = goost::Socket { .. };
    assert(goost::connect(c2, ep) == goost::Err.Ok);
    var peer2 = goost::Socket { .. };
    assert(goost::accept_blocking(acc, peer2) == goost::Err.Ok);
    assert(goost::write_all_blocking(c2, "bye") == 3);
    goost::shutdown_both(c2);
    var expect = 0;
    while expect < 3 {
        expect += goost::read_some_blocking(peer2, buf[..3]);
    }
    assert(goost::async_read_some(ctx, peer2, buf[..], 2) == goost::Err.Ok);
    var got_eof = false;
    ctx.run() { ev =>
        if ev.tag == 2 {
            assert(ev.err == goost::Err.Eof);
            assert(ev.n == 0);
            got_eof = true;
        }
    };
    assert(got_eof);
    goost::close(ctx, peer2);
    goost::close(c2);
    goost::close(ctx, peer);
    goost::close(acc);

    // --- connecting to a port nobody listens on is refused ----------------
    var dead = goost::Socket { .. };
    assert(goost::connect(dead, goost::make_endpoint(0x7f000001, 1)) == goost::Err.Refused);
    assert(!goost::is_open(dead));

    // --- the async form reports the same error ---------------------------
    var dead2 = goost::Socket { .. };
    assert(goost::connect_async(ctx, dead2, goost::make_endpoint(0x7f000001, 1), 3) == goost::Err.Ok);
    var refused = false;
    ctx.run() { ev =>
        assert(ev.op == goost::Op.Connect);
        refused = ev.err == goost::Err.Refused || ev.err == goost::Err.TimedOut;
        goost::close(ctx, dead2);
    };
    assert(refused);

    print("errors ok");
}
