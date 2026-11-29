// A steady_timer ticker, the asio tutorial's first program.
//
// Two timers are in flight at once — a 250 ms tick and a 2 s stop — and the
// run block tells them apart by tag. Nothing allocates: the handlers are
// the block, inlined into the reactor loop.
import goost from "../../..";
import goost.asio;

fn main() {
    var ctx = asio::Context { .. };
    if asio::init(ctx) != asio::Err.Ok { abort("epoll"); }

    var tick = asio::make_timer(ctx);
    var stop_at = asio::make_timer(ctx);
    asio::expires_after(tick, 250);
    asio::expires_after(stop_at, 2000);
    asio::async_wait(ctx, tick, 1);
    asio::async_wait(ctx, stop_at, 2);

    var ticks = 0;
    ctx.run() { ev =>
        match ev.tag {
            1 => {
                ticks += 1;
                print("tick ", ticks, " at ", asio::now_ns() / 1000000, " ms");
                asio::expires_after(tick, 250);
                asio::async_wait(ctx, tick, 1);
            },
            2 => {
                print("stop after ", ticks, " ticks");
                asio::cancel_timer(ctx, tick);
                asio::stop(ctx);
            },
            _ => {},
        }
    };
    print("ticker done");
}
