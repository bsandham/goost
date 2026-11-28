// Timers: ordering, one-shot delivery, cancellation, and run() returning
// when the work is gone.
import goost from "..";
import goost.io;

fn main() {
    var ctx = goost::Context { .. };
    assert(goost::init(ctx) == goost::Err.Ok);

    var t1 = goost::make_timer(ctx);
    var t2 = goost::make_timer(ctx);
    goost::expires_after(t1, 30);
    goost::expires_after(t2, 10);
    assert(goost::async_wait(ctx, t1, 1) == goost::Err.Ok);
    assert(goost::async_wait(ctx, t2, 2) == goost::Err.Ok);

    var order: i64[>..] = [];
    let n = ctx.run() { ev => order.push(ev.tag) };
    assert(n == 2);
    assert(order.len == 2);
    assert(order[0] == 2);   // the 10 ms timer first
    assert(order[1] == 1);

    // A timer that is cancelled reports Aborted, as asio does, and does not
    // fire afterwards.
    var t3 = goost::make_timer(ctx);
    goost::expires_after(t3, 40);
    assert(goost::async_wait(ctx, t3, 3) == goost::Err.Ok);
    goost::cancel_timer(ctx, t3);
    var errs: goost::Err[>..] = [];
    var tags: i64[>..] = [];
    let n2 = ctx.run() { ev => { errs.push(ev.err); tags.push(ev.tag); } };
    assert(n2 == 1);
    assert(tags[0] == 3);
    assert(errs[0] == goost::Err.Aborted);

    // No work left: run returns at once with 0.
    assert((ctx.run() { ev => assert(false) }) == 0);

    // A context with only a far-future timer does not spin: poll() sees no
    // completion, and run_one() would block, so only poll is used here.
    var t4 = goost::make_timer(ctx);
    goost::expires_after(t4, 100000);
    goost::async_wait(ctx, t4, 4);
    let t0 = goost::now_ns();
    let n3 = ctx.poll() { ev => assert(false) };
    let dt = goost::now_ns() - t0;
    assert(n3 == 0);
    assert(dt < 50000000);   // poll never sleeps on a timer
    goost::cancel_timer(ctx, t4);
    ctx.run() { ev => assert(ev.err == goost::Err.Aborted) };

    // asio: stop() makes run return at once; restart() lets it run again.
    goost::stop(ctx);
    goost::post(ctx, 9);
    assert((ctx.run() { ev => assert(false) }) == 0);
    assert(goost::stopped(ctx));
    goost::restart(ctx);
    var seen = 0;
    ctx.run() { ev => seen = ev.tag; };
    assert(seen == 9);

    print("timer ok");
}
