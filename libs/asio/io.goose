// asio::Context — the io_context: an epoll reactor with asio's completion
// semantics.
//
// In Boost.Asio a handler is a heap-allocated callable the context stores
// until the operation finishes. Goose has no closures and cannot store a
// function value in data, so an operation is identified by a *tag* (an
// i64 the caller chooses, asio's "user data") and completions are
// delivered to the block passed to run():
//
//     ctx.run() { ev => handle(ev) };
//
// The block is inlined into the context's loop, so dispatching a completion
// costs a tag read and a jump — there is no type erasure, no allocation and
// no indirect call anywhere in the hot path. A handler's captured state is
// the enclosing function's locals, exactly what a lambda captures in Asio,
// but it is checked and stack-resident rather than heap-allocated.

namespace asio;
import .common;

// What finished. Accept and Connect map to asio's async_accept/async_connect,
// Read/Write to async_read[_some]/async_write[_some], Timer to a
// steady_timer, Post/Defer to post()/post_defer().
enum Op { Accept, Connect, Read, Write, Timer, Post, Defer }

// One completed operation.
//   tag  the caller's tag (asio's handler identity)
//   fd   the socket the operation ran on; for Accept, the listening socket,
//        with the accepted socket in `n`
//   n    bytes transferred, or the accepted fd for Accept
//   err  why it finished; Ok on success
struct Event {
    op: Op,
    tag: i64,
    fd: i32,
    n: i64,
    err: Err,
}

// The two directions are independent, so a socket may have a read and a
// write in flight at once, as asio allows.
let KIND_READ: u8 = 0;
let KIND_ACCEPT: u8 = 1;
let KIND_WRITE: u8 = 0;
let KIND_CONNECT: u8 = 1;

struct ReadOp {
    active: bool,
    kind: u8,
    tag: i64,
    buf: u8[:],
    off: i64,
    all: bool,
}

struct WriteOp {
    active: bool,
    kind: u8,
    tag: i64,
    buf: const u8[:],
    off: i64,
    all: bool,
}

// A pending timer.
struct TimerEnt {
    deadline: i64,
    tag: i64,
    id: i64,
}

// A steady_timer. Its id is assigned by the context it is made in; a timer
// with id 0 is not registered anywhere yet.
struct Timer {
    id: i64 = 0,
    deadline: i64 = 0,
}

// The reactor's event buffer: one epoll_wait may return up to this many
// ready descriptors per pass.
let EVBUF: i64 = 256;

// The context is a root struct: its fields grow independently, and it is
// owned by exactly one thread, which is what lets Goose skip strands,
// mutexes and atomic reference counts here.
root struct Context {
    epfd: i32 = -1,
    stopped: bool = false,
    work: i64 = 0,
    nops: i64 = 0,
    next_id: i64 = 0,
    posts: Event[>..] = [],
    post_head: i64 = 0,
    rds: ReadOp[>..] = [],
    wrs: WriteOp[>..] = [],
    reg: u8[>..] = [],          // 1 once the fd is in the epoll set
    armed: u8[>..] = [],        // interest the kernel last armed
    persist: bool = false,      // keep interest armed: no EPOLLONESHOT, no per-op MOD
    timers: TimerEnt[>..] = [],
    ntimers: i64 = 0,
    evbuf: EpollEvent[EVBUF],
}

fn init(c: Context&) -> Err {
    if c.epfd >= 0 { return Err.Ok; }
    c.epfd = epoll_create1(EPOLL_CLOEXEC);
    if c.epfd < 0 { return errno_to_err(last_errno()); }
    ignore_sigpipe();
    return Err.Ok;
}

fn is_open(c: Context&) -> bool { return c.epfd >= 0; }

// Keep the kernel's interest in a descriptor armed across completions, the
// way a hand-written epoll server does, instead of EPOLLONESHOT with one
// EPOLL_CTL_MOD per operation. Set it before the first operation.
//
// Asio's epoll_reactor, and goost by default, register with EPOLLONESHOT: the
// kernel drops the interest when it reports an event, so the reactor has to
// issue an EPOLL_CTL_MOD when the handler starts the next operation. That is
// one syscall per operation on top of the recv or send itself.
//
// With persistent arming the interest survives the event. A handler that
// starts the next operation in the same direction as the one that finished
// (read, then read again; or read, write, read as an echo server does) finds
// the mask already armed and issues no MOD at all. The price is that the
// kernel keeps reporting a descriptor while data or buffer space is there,
// so the reactor must drop the interest itself when it reports a direction no
// operation is waiting on; that is the `spare` path in dispatch_ready(), and
// it costs a MOD only in that case — pipelined input, or a handler that stops
// reading for a while.
fn persist_interest(c: Context&) { c.persist = true; }

fn work_started(c: Context&) { c.work += 1; }
fn work_finished(c: Context&) { if c.work > 0 { c.work -= 1; } }
fn stop(c: Context&) { c.stopped = true; }
fn restart(c: Context&) { c.stopped = false; }
fn stopped(c: Context&) -> bool { return c.stopped; }

fn has_work(c: Context&) -> bool {
    if c.post_head < c.posts.len { return true; }
    if c.ntimers > 0 { return true; }
    if c.nops > 0 { return true; }
    return c.work > 0;
}

fn post(c: Context&, tag: i64) { c.posts.push(Event { op: Op.Post, tag: tag, fd: -1, n: 0, err: Err.Ok }); }

fn post_defer(c: Context&, tag: i64) { c.posts.push(Event { op: Op.Defer, tag: tag, fd: -1, n: 0, err: Err.Ok }); }

// Grow the per-fd tables so that `fd` is a valid index.
fn ensure_fd(c: Context&, fd: i32) {
    while c.reg.len <= fd {
        c.reg.push(0);
        c.armed.push(0);
        c.rds.push(ReadOp { .. });
        c.wrs.push(WriteOp { .. });
    }
}

fn drop_posts(c: Context&) {
    c.posts.clear();
    c.post_head = 0;
}

// Arm the kernel's interest mask to match the two operation slots.
//
// The descriptor is registered once, with EPOLLONESHOT, and every later
// change is one EPOLL_CTL_MOD — the scheme asio's epoll_reactor uses. One
// shot is what makes it safe to leave a descriptor registered with no
// operation pending: after an event it is disarmed, so a socket with
// unread data cannot spin a level-triggered wait. Completing a read and
// starting a write therefore costs one EPOLL_CTL_MOD, not DEL + ADD.
fn refresh(c: Context&, fd: i32) -> bool {
    let i = fd as i64;
    guard i < c.reg.len else { return false; }
    var mask: u32 = 0;
    if c.rds[i].active { mask |= EPOLLIN; }
    if c.wrs[i].active { mask |= EPOLLOUT; }
    var flags: u32 = EPOLLRDHUP;
    if !c.persist { flags |= EPOLLONESHOT; }
    if c.reg[i] == 0 {
        if mask != 0 {
            var ev = EpollEvent { events: mask | flags, data: fd as u64 };
            if epoll_ctl(c.epfd, EPOLL_CTL_ADD, fd, ev) == 0 {
                c.reg[i] = 1;
                c.armed[i] = mask as u8;
            } else {
                return false;
            }
        }
    } else if c.armed[i] != mask as u8 {
        var ev = EpollEvent { events: mask | flags, data: fd as u64 };
        if epoll_ctl(c.epfd, EPOLL_CTL_MOD, fd, ev) == 0 {
            c.armed[i] = mask as u8;
        } else {
            return false;
        }
    }
    return true;
}

fn complete_read(c: Context&, fd: i32, ev: Event) {
    let i = fd as i64;
    guard c.rds[i].active else { return; }
    c.rds[i] = ReadOp { .. };
    c.nops -= 1;
    c.posts.push(ev);
}

fn complete_write(c: Context&, fd: i32, ev: Event) {
    let i = fd as i64;
    guard c.wrs[i].active else { return; }
    c.wrs[i] = WriteOp { .. };
    c.nops -= 1;
    c.posts.push(ev);
}

// ---- initiating operations ---------------------------------------------

// Read into `buf`; `all` means fill the whole buffer (asio's async_read)
// rather than return what one read gives (async_read_some).
fn start_read(c: Context&, fd: i32, buf: u8[:], tag: i64, all: bool) -> Err {
    guard fd >= 0 else { return Err.Invalid; }
    guard buf.len > 0 else { return Err.Invalid; }
    ensure_fd(c, fd);
    let i = fd as i64;
    if c.rds[i].active { return Err.Busy; }
    c.rds[i] = ReadOp { active: true, kind: KIND_READ, tag: tag, buf: buf, off: 0, all: all };
    c.nops += 1;
    if !refresh(c, fd) {
        c.rds[i] = ReadOp { .. };
        c.nops -= 1;
        return Err.Invalid;
    }
    return Err.Ok;
}

// Wait for one connection on a listening socket.
fn start_accept(c: Context&, lfd: i32, tag: i64) -> Err {
    guard lfd >= 0 else { return Err.Invalid; }
    ensure_fd(c, lfd);
    let i = lfd as i64;
    if c.rds[i].active { return Err.Busy; }
    c.rds[i] = ReadOp { active: true, kind: KIND_ACCEPT, tag: tag, off: 0, all: false, .. };
    c.nops += 1;
    if !refresh(c, lfd) {
        c.rds[i] = ReadOp { .. };
        c.nops -= 1;
        return Err.Invalid;
    }
    return Err.Ok;
}

// Write `data`; `all` means the whole slice (asio's async_write). The first
// attempt happens here, so a write the socket accepts at once costs one
// send() and one queued completion, with no epoll round trip.
fn start_write(c: Context&, fd: i32, data: const u8[:], tag: i64, all: bool) -> Err {
    guard fd >= 0 else { return Err.Invalid; }
    ensure_fd(c, fd);
    let i = fd as i64;
    if c.wrs[i].active { return Err.Busy; }
    if data.len == 0 {
        c.posts.push(Event { op: Op.Write, tag: tag, fd: fd, n: 0, err: Err.Ok });
        return Err.Ok;
    }
    var off: i64 = 0;
    loop {
        let n = send(fd, data[off], data.len - off, MSG_NOSIGNAL);
        if n > 0 {
            off += n;
            if !all || off == data.len {
                c.posts.push(Event { op: Op.Write, tag: tag, fd: fd, n: off, err: Err.Ok });
                return Err.Ok;
            }
            continue;
        }
        if n == 0 {
            if !all { break; }
            c.posts.push(Event { op: Op.Write, tag: tag, fd: fd, n: off, err: Err.BrokenPipe });
            return Err.Ok;
        }
        let e = last_errno();
        if e == EAGAIN || e == EINTR { break; }
        if e == EPIPE { c.posts.push(Event { op: Op.Write, tag: tag, fd: fd, n: off, err: Err.BrokenPipe }); return Err.Ok; }
        c.posts.push(Event { op: Op.Write, tag: tag, fd: fd, n: off, err: errno_to_err(e) });
        return Err.Ok;
    }
    c.wrs[i] = WriteOp { active: true, kind: KIND_WRITE, tag: tag, buf: data, off: off, all: all };
    c.nops += 1;
    if !refresh(c, fd) {
        c.wrs[i] = WriteOp { .. };
        c.nops -= 1;
        return Err.Invalid;
    }
    return Err.Ok;
}

// Wait for a non-blocking connect() to finish; net::connect_async issues
// the connect and hands the fd here.
fn start_connect(c: Context&, fd: i32, tag: i64) -> Err {
    guard fd >= 0 else { return Err.Invalid; }
    ensure_fd(c, fd);
    let i = fd as i64;
    if c.wrs[i].active { return Err.Busy; }
    c.wrs[i] = WriteOp { active: true, kind: KIND_CONNECT, tag: tag, off: 0, all: false, .. };
    c.nops += 1;
    if !refresh(c, fd) {
        c.wrs[i] = WriteOp { .. };
        c.nops -= 1;
        return Err.Invalid;
    }
    return Err.Ok;
}

// Drop the reactor's record of `fd` after it is closed, so that a reused
// fd number starts with no interest, no armed mask and no stale operation
// (the kernel forgets a closed descriptor by itself).
fn forget_fd(c: Context&, fd: i32) {
    guard fd >= 0 else { return; }
    let i = fd as i64;
    guard i < c.reg.len else { return; }
    if c.reg[i] == 1 {
        var ev = EpollEvent { events: 0, data: 0 };
        epoll_ctl(c.epfd, EPOLL_CTL_DEL, fd, ev);
    }
    c.reg[i] = 0;
    c.armed[i] = 0;
    c.rds[i] = ReadOp { .. };
    c.wrs[i] = WriteOp { .. };
}

// Cancel every operation on `fd`, delivering asio's operation_aborted.
fn cancel_fd(c: Context&, fd: i32) {
    guard fd >= 0 else { return; }
    let i = fd as i64;
    guard i < c.rds.len else { return; }
    if c.rds[i].active {
        let tag = c.rds[i].tag;
        // A pending accept is not a read: report it as Op.Accept with
        // n == -1, matching on_readable's accept-error convention, so a
        // handler matching on Op.Accept sees the cancellation.
        let op = if c.rds[i].kind == KIND_ACCEPT { Op.Accept } else { Op.Read };
        let n = if op == Op.Accept { -1 } else { 0 };
        complete_read(c, fd, Event { op: op, tag: tag, fd: fd, n: n, err: Err.Aborted });
    }
    if c.wrs[i].active {
        let kind = c.wrs[i].kind;
        let tag = c.wrs[i].tag;
        let op = if kind == KIND_CONNECT { Op.Connect } else { Op.Write };
        complete_write(c, fd, Event { op: op, tag: tag, fd: fd, n: 0, err: Err.Aborted });
    }
}

// ---- timers -------------------------------------------------------------

// Sift entry i up toward the root of the min-heap.
fn timer_sift_up(c: Context&, i: i64) {
    var k = i;
    while k > 0 {
        let parent = (k - 1) / 2;
        if c.timers[parent].deadline <= c.timers[k].deadline { break; }
        let tmp = c.timers[parent];
        c.timers[parent] = c.timers[k];
        c.timers[k] = tmp;
        k = parent;
    }
}

fn timer_sift_down(c: Context&, i: i64) {
    var k = i;
    let n = c.timers.len;
    loop {
        let l = k * 2 + 1;
        let r = l + 1;
        var m = k;
        if l < n && c.timers[l].deadline < c.timers[m].deadline { m = l; }
        if r < n && c.timers[r].deadline < c.timers[m].deadline { m = r; }
        if m == k { break; }
        let tmp = c.timers[m];
        c.timers[m] = c.timers[k];
        c.timers[k] = tmp;
        k = m;
    }
}

fn make_timer(c: Context&) -> Timer {
    c.next_id += 1;
    return Timer { id: c.next_id, deadline: now_ns() };
}

fn expires_after(t: Timer&, ms: i64) { t.deadline = now_ns() + ms * 1000000; }
fn expires_at(t: Timer&, ns: i64) { t.deadline = ns; }

fn async_wait(c: Context&, t: Timer, tag: i64) -> Err {
    guard t.id != 0 else { return Err.Invalid; }
    c.timers.push(TimerEnt { deadline: t.deadline, tag: tag, id: t.id });
    c.ntimers += 1;
    timer_sift_up(c, c.timers.len - 1);
    return Err.Ok;
}

// Cancel a timer's outstanding waits, completing each with Aborted, as
// asio::steady_timer::cancel() does.
fn cancel_timer(c: Context&, t: Timer) {
    if c.timers.len == 0 { return; }
    var kept: TimerEnt[>..] = [];
    for e in c.timers {
        if e.id == t.id {
            c.posts.push(Event { op: Op.Timer, tag: e.tag, fd: -1, n: 0, err: Err.Aborted });
            c.ntimers -= 1;
        } else {
            kept.push(e);
        }
    }
    c.timers.clear();
    for e in kept {
        c.timers.push(e);
        timer_sift_up(c, c.timers.len - 1);
    }
}

// Milliseconds until the earliest live timer, -1 when there is none. `now` is
// the iteration's clock reading, so the loop calls the clock once.
fn next_timeout_ms(c: Context&, now: i64) -> i32 {
    if c.timers.len == 0 { return -1; }
    let d = c.timers[0].deadline - now;
    if d <= 0 { return 0; }
    let ms = (d + 999999) / 1000000;
    if ms > 2147483647 { return 2147483647; }   // epoll_wait takes an int
    return ms as i32;
}

fn pop_due_timer(c: Context&, now: i64) -> bool {
    guard c.timers.len > 0 else { return false; }
    if c.timers[0].deadline > now { return false; }
    let e = c.timers[0];
    let last = c.timers.pop();
    if c.timers.len > 0 {
        c.timers[0] = last;
        timer_sift_down(c, 0);
    }
    c.ntimers -= 1;
    c.posts.push(Event { op: Op.Timer, tag: e.tag, fd: -1, n: 0, err: Err.Ok });
    return true;
}

// ---- readiness ----------------------------------------------------------

fn on_readable(c: Context&, fd: i32) {
    let i = fd as i64;
    guard c.rds[i].active else { return; }
    let tag = c.rds[i].tag;
    if c.rds[i].kind == KIND_ACCEPT {
        // asio's acceptor holds one pending accept, so take one connection.
        c.rds[i] = ReadOp { .. };
        c.nops -= 1;
        // With persistent arming the listening socket stays armed, so the
        // next connection is reported without a MOD; without it the kernel
        // dropped the interest on delivery and it has to be re-armed here.
        if !c.persist { refresh(c, fd); }
        let cfd = accept4(fd, 0, 0, SOCK_NONBLOCK | SOCK_CLOEXEC);
        if cfd >= 0 {
            c.posts.push(Event { op: Op.Accept, tag: tag, fd: fd, n: cfd, err: Err.Ok });
        } else {
            let e = last_errno();
            if e != EAGAIN {
                c.posts.push(Event { op: Op.Accept, tag: tag, fd: fd, n: -1, err: errno_to_err(e) });
            } else {
                // Readiness was reported but the connection was gone by the
                // time accept ran; report it as an abort so the caller re-arms.
                c.posts.push(Event { op: Op.Accept, tag: tag, fd: fd, n: -1, err: Err.Aborted });
            }
        }
        return;
    }
    let op = c.rds[i];          // one read of the slot; the work below uses locals
    let buf = op.buf;
    let off = op.off;
    let n = recv(fd, buf[off], buf.len - off, 0);
    if n > 0 {
        let total = off + n;
        if op.all && total < buf.len {
            c.rds[i].off = total;   // store back only when more is expected
            return;
        }
        complete_read(c, fd, Event { op: Op.Read, tag: tag, fd: fd, n: total, err: Err.Ok });
        return;
    }
    if n == 0 {
        complete_read(c, fd, Event { op: Op.Read, tag: tag, fd: fd, n: off, err: Err.Eof });
        return;
    }
    let e = last_errno();
    if e == EAGAIN || e == EINTR { return; }
    complete_read(c, fd, Event { op: Op.Read, tag: tag, fd: fd, n: off, err: errno_to_err(e) });
}

fn on_writable(c: Context&, fd: i32) {
    let i = fd as i64;
    guard c.wrs[i].active else { return; }
    let op = c.wrs[i];          // one read of the slot: the send loop is over locals
    let tag = op.tag;
    if op.kind == KIND_CONNECT {
        var soerr: i32 = 0;
        var slen: u32 = 4;
        let rc = getsockopt(fd, SOL_SOCKET, SO_ERROR, soerr, slen);
        let e = if rc == 0 { soerr } else { last_errno() };
        complete_write(c, fd, Event { op: Op.Connect, tag: tag, fd: fd, n: 0, err: errno_to_err(e) });
        return;
    }
    let data = op.buf;
    var off = op.off;
    loop {
        let n = send(fd, data[off], data.len - off, MSG_NOSIGNAL);
        if n > 0 {
            off += n;
            if !op.all || off == data.len {
                complete_write(c, fd, Event { op: Op.Write, tag: tag, fd: fd, n: off, err: Err.Ok });
                return;
            }
            continue;
        }
        if n == 0 && op.all {
            complete_write(c, fd, Event { op: Op.Write, tag: tag, fd: fd, n: off, err: Err.BrokenPipe });
            return;
        }
        let e = last_errno();
        if e == EAGAIN || e == EINTR {
            c.wrs[i].off = off;     // the one place progress is stored back
            return;
        }
        complete_write(c, fd, Event { op: Op.Write, tag: tag, fd: fd, n: off, err: errno_to_err(e) });
        return;
    }
}

fn on_error(c: Context&, fd: i32) {
    let i = fd as i64;
    var soerr: i32 = 0;
    var slen: u32 = 4;
    var e: i32 = 0;
    if getsockopt(fd, SOL_SOCKET, SO_ERROR, soerr, slen) == 0 { e = soerr; }
    if e == 0 { e = ECONNRESET; }
    if c.rds[i].active {
        let tag = c.rds[i].tag;
        let op = if c.rds[i].kind == KIND_ACCEPT { Op.Accept } else { Op.Read };
        let n = if op == Op.Accept { -1 } else { 0 };
        complete_read(c, fd, Event { op: op, tag: tag, fd: fd, n: n, err: errno_to_err(e) });
    }
    if c.wrs[i].active {
        let kind = c.wrs[i].kind;
        let tag = c.wrs[i].tag;
        let op = if kind == KIND_CONNECT { Op.Connect } else { Op.Write };
        complete_write(c, fd, Event { op: op, tag: tag, fd: fd, n: 0, err: errno_to_err(e) });
    }
}

fn dispatch_ready(c: Context&, fd: i32, mask: u32) {
    let i = fd as i64;
    guard i < c.armed.len else { return; }
    if !c.persist {
        // EPOLLONESHOT: the kernel disarmed this descriptor when it reported.
        c.armed[i] = 0;
    }
    // A direction reported with no operation waiting on it: persistent
    // arming has to stop the kernel from reporting it again, so refresh()
    // below drops the interest.
    var spare = false;
    if (mask & EPOLLIN) != 0 {
        if c.rds[i].active { on_readable(c, fd); } else { spare = true; }
    }
    if (mask & EPOLLOUT) != 0 {
        if c.wrs[i].active { on_writable(c, fd); } else { spare = true; }
    }
    if (mask & (EPOLLERR | EPOLLHUP)) != 0 {
        on_error(c, fd);
        spare = true;
    }
    // Re-arm whatever is still pending (a read that hit EAGAIN, the other
    // direction of a completed pair), one MOD at most. With persistent
    // arming the interest is still in place unless a direction came back
    // spare, in which case the handler's next start_* re-arms it.
    if spare || !c.persist { refresh(c, fd); }
}

// ---- the loop -----------------------------------------------------------

// Run at most `max` completions (negative: no limit) through `F`. With
// `block`, wait for the kernel when nothing is queued.
fn drive<F: fn(Event)>(c: Context&, max: i64, wait: bool) -> i64 {
    // asio: stop() makes run() return at once; restart() is how a program
    // says it wants the context to run again.
    if c.stopped { return 0; }
    var handled: i64 = 0;
    loop {
        // 1. queued completions, in order
        while c.post_head < c.posts.len {
            let ev = c.posts[c.post_head];
            c.post_head += 1;
            F(ev);
            handled += 1;
            if c.stopped { return handled; }
            if max >= 0 && handled >= max { return handled; }
        }
        drop_posts(c);

        // 2. due timers
        let now = now_ns();
        loop { guard pop_due_timer(c, now) else { break; } }
        if c.post_head < c.posts.len { continue; }

        // 3. nothing left to do
        if !has_work(c) { return handled; }

        // 4. wait for readiness
        let timeout = if wait { next_timeout_ms(c, now) } else { 0 };
        let n = epoll_wait(c.epfd, c.evbuf[0], EVBUF as i32, timeout);
        if n < 0 {
            let e = last_errno();
            if e == EINTR { continue; }
            return handled;
        }
        for i in n {
            let fd = c.evbuf[i].data as i32;
            dispatch_ready(c, fd, c.evbuf[i].events);
        }
        if !wait {
            // poll(): one non-blocking pass, then deliver what it queued.
            while c.post_head < c.posts.len {
                let ev = c.posts[c.post_head];
                c.post_head += 1;
                F(ev);
                handled += 1;
                if c.stopped { return handled; }
                if max >= 0 && handled >= max { return handled; }
            }
            drop_posts(c);
            return handled;
        }
    }
}

fn run<F: fn(Event)>(c: Context&) -> i64 { return drive(c, -1, true, F); }
fn run_one<F: fn(Event)>(c: Context&) -> i64 { return drive(c, 1, true, F); }
fn poll<F: fn(Event)>(c: Context&) -> i64 { return drive(c, -1, false, F); }
