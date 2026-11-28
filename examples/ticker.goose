// A steady_timer ticker, the asio tutorial's first program.
//
// Two timers are in flight at once — a 250 ms tick and a 2 s stop — and the
// run block tells them apart by tag. Nothing allocates: the handlers are
// the block, inlined into the reactor loop.
import goost from "..";
import goost.io;

fn main() {
    var ctx = goost::Context { .. };
    if goost::init(ctx) != goost::Err.Ok { abort("epoll"); }

    var tick = goost::make_timer(ctx);
    var stop_at = goost::make_timer(ctx);
    goost::expires_after(tick, 250);
    goost::expires_after(stop_at, 2000);
    goost::async_wait(ctx, tick, 1);
    goost::async_wait(ctx, stop_at, 2);

    var ticks = 0;
    ctx.run() { ev =>
        match ev.tag {
            1 => {
                ticks += 1;
                print("tick ", ticks, " at ", goost::now_ns() / 1000000, " ms");
                goost::expires_after(tick, 250);
                goost::async_wait(ctx, tick, 1);
            },
            2 => {
                print("stop after ", ticks, " ticks");
                goost::cancel_timer(ctx, tick);
                goost::stop(ctx);
            },
            _ => {},
        }
    };
    print("ticker done");
}
