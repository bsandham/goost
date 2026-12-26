// TCP sockets with asio's shape: an address, a socket, an acceptor, and
// async operations whose completions arrive at io::run().
//
// Everything here is non-blocking: sockets are created with
// SOCK_NONBLOCK|SOCK_CLOEXEC, so the same calls work for a reactor and for
// a plain blocking helper. A Socket is just the fd — no shared pointer, no
// reference count, no executor inside it. The context is passed explicitly
// to an async call, which is what makes "which thread owns this socket" a
// compile-time, not a runtime, question.

namespace asio;
import .common;
import .io;

// IPv4 endpoint, host byte order (0x7f000001 is 127.0.0.1).
struct Endpoint { ip: u32, port: u16 }

fn bswap32(v: u32) -> u32 {
    return ((v & 0x000000ff) << 24) | ((v & 0x0000ff00) << 8) |
           ((v & 0x00ff0000) >> 8) | ((v & 0xff000000) >> 24);
}

fn make_endpoint(ip: u32, port: u16) -> Endpoint { return Endpoint { ip: ip, port: port }; }

// 127.0.0.1, as the four dotted decimal parts.
fn make_address4(text: const u8[:], port: u16) -> Endpoint, bool {
    var parts: u32[4] = [0; 4];
    var part = 0;
    var digits = 0;
    var cur: u32 = 0;
    for ch in text {
        if ch == '.' {
            if digits == 0 || part >= 3 { return Endpoint { .. }, false; }
            parts[part] = cur;
            part += 1;
            cur = 0;
            digits = 0;
        } else if ch >= '0' && ch <= '9' {
            cur = cur * 10 + (ch - '0');
            if cur > 255 { return Endpoint { .. }, false; }
            digits += 1;
        } else {
            return Endpoint { .. }, false;
        }
    }
    if digits == 0 || part != 3 { return Endpoint { .. }, false; }
    parts[3] = cur;
    let ip = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3];
    return Endpoint { ip: ip, port: port }, true;
}

fn format(out: u8[>..]&, ep: Endpoint) {
    format(out, (ep.ip >> 24) & 0xff, ".", (ep.ip >> 16) & 0xff, ".",
           (ep.ip >> 8) & 0xff, ".", ep.ip & 0xff, ":", ep.port);
}

fn to_sockaddr(ep: Endpoint, out: SockAddrIn&) {
    out.family = AF_INET as u16;
    out.port = bswap16(ep.port);
    out.addr = bswap32(ep.ip);
    out.zero = 0;
}

fn from_sockaddr(a: SockAddrIn&) -> Endpoint {
    return Endpoint { ip: bswap32(a.addr), port: bswap16(a.port) };
}

// Resolve a host name to IPv4 endpoints with getaddrinfo, through the
// package's C shim. Results are appended to `out`.
fn resolve(host: const u8[:], port: u16, out: Endpoint[>..]&) -> Err {
    guard host.len > 0 else { return Err.Invalid; }
    var ips: u32[16] = [0; 16];
    let n = gs_goost_resolve4(host[0], host.len, port, ips[0], 16);
    if n < 0 { return Err.NameResolution; }
    for i in n { out.push(Endpoint { ip: ips[i], port: port }); }
    return Err.Ok;
}

// ---- socket -------------------------------------------------------------

struct Socket { fd: i32 = -1 }

fn open(s: Socket&) -> Err {
    guard s.fd < 0 else { return Err.Busy; }
    s.fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if s.fd < 0 { return errno_to_err(last_errno()); }
    return Err.Ok;
}

fn is_open(s: Socket) -> bool { return s.fd >= 0; }
fn native(s: Socket) -> i32 { return s.fd; }

fn set_option(s: Socket, level: i32, name: i32, value: i32) -> Err {
    guard s.fd >= 0 else { return Err.Invalid; }
    var v = value;
    if setsockopt(s.fd, level, name, v, 4) != 0 { return errno_to_err(last_errno()); }
    return Err.Ok;
}

fn no_delay(s: Socket, on: bool) -> Err {
    return set_option(s, IPPROTO_TCP, TCP_NODELAY, if on { 1 } else { 0 });
}
fn keep_alive(s: Socket, on: bool) -> Err {
    return set_option(s, SOL_SOCKET, SO_KEEPALIVE, if on { 1 } else { 0 });
}
fn reuse_address(s: Socket, on: bool) -> Err {
    return set_option(s, SOL_SOCKET, SO_REUSEADDR, if on { 1 } else { 0 });
}
fn reuse_port(s: Socket, on: bool) -> Err {
    return set_option(s, SOL_SOCKET, SO_REUSEPORT, if on { 1 } else { 0 });
}

fn local_endpoint(s: Socket) -> Endpoint, bool {
    var a = SockAddrIn { .. };
    var len: u32 = 16;
    if s.fd < 0 || getsockname(s.fd, a, len) != 0 { return Endpoint { .. }, false; }
    return from_sockaddr(a), true;
}

fn remote_endpoint(s: Socket) -> Endpoint, bool {
    var a = SockAddrIn { .. };
    var len: u32 = 16;
    if s.fd < 0 || getpeername(s.fd, a, len) != 0 { return Endpoint { .. }, false; }
    return from_sockaddr(a), true;
}

// A blocking connect, for clients and tests: the socket is made blocking
// for the call and non-blocking again afterwards.
fn connect(s: Socket&, ep: Endpoint) -> Err {
    if s.fd < 0 { let e = open(s); if e != Err.Ok { return e; } }
    var sa = SockAddrIn { .. };
    to_sockaddr(ep, sa);
    fcntl(s.fd, 4, 0);   // F_SETFL, 0: clear O_NONBLOCK
    if connect(s.fd, sa, 16) != 0 {
        let e = errno_to_err(last_errno());
        close(s.fd);
        s.fd = -1;
        return e;
    }
    gs_goost_set_nonblock(s.fd);
    return Err.Ok;
}

// asio's async_connect: issue a non-blocking connect and complete when the
// kernel says whether it worked.
fn connect_async(c: Context&, s: Socket&, ep: Endpoint, tag: i64) -> Err {
    var e = Err.Ok;
    if s.fd < 0 { e = open(s); }
    if e != Err.Ok { return e; }
    var sa = SockAddrIn { .. };
    to_sockaddr(ep, sa);
    let rc = connect(s.fd, sa, 16);
    if rc == 0 {
        c.posts.push(Event { op: Op.Connect, tag: tag, fd: s.fd, n: 0, err: Err.Ok });
        return Err.Ok;
    }
    let en = last_errno();
    if en == EINPROGRESS || en == EAGAIN || en == EALREADY {
        return start_connect(c, s.fd, tag);
    }
    if en == EISCONN { c.posts.push(Event { op: Op.Connect, tag: tag, fd: s.fd, n: 0, err: Err.Ok }); return Err.Ok; }
    let err = errno_to_err(en);
    close(s.fd);
    s.fd = -1;
    c.posts.push(Event { op: Op.Connect, tag: tag, fd: -1, n: 0, err: err });
    return Err.Ok;
}

// ---- async I/O ----------------------------------------------------------

fn async_read_some(c: Context&, s: Socket, buf: u8[:], tag: i64) -> Err {
    return start_read(c, s.fd, buf, tag, false);
}

fn async_read(c: Context&, s: Socket, buf: u8[:], tag: i64) -> Err {
    return start_read(c, s.fd, buf, tag, true);
}

fn async_write_some(c: Context&, s: Socket, data: const u8[:], tag: i64) -> Err {
    return start_write(c, s.fd, data, tag, false);
}

fn async_write(c: Context&, s: Socket, data: const u8[:], tag: i64) -> Err {
    return start_write(c, s.fd, data, tag, true);
}

// Blocking one-shot helpers for tests and simple clients. They assume the
// socket is blocking (connect() leaves it non-blocking, so these spin on
// EAGAIN with a yield).
fn read_some_blocking(s: Socket, buf: u8[:]) -> i64 {
    loop {
        let n = recv(s.fd, buf[0], buf.len, 0);
        if n >= 0 { return n; }
        let e = last_errno();
        if e != EAGAIN && e != EINTR { return -1; }
        sleep_ms(0);
    }
}

fn write_all_blocking(s: Socket, data: const u8[:]) -> i64 {
    var off: i64 = 0;
    while off < data.len {
        let n = send(s.fd, data[off], data.len - off, MSG_NOSIGNAL);
        if n > 0 { off += n; continue; }
        let e = last_errno();
        if e != EAGAIN && e != EINTR { return -1; }
        sleep_ms(0);
    }
    return off;
}

fn shutdown_both(s: Socket) { if s.fd >= 0 { shutdown(s.fd, SHUT_RDWR); } }

// By reference, so clearing fd reaches the caller: a by-value close
// would leave is_open(s) true and a second close could close a reused fd.
fn close(s: Socket&) {
    if s.fd >= 0 { close(s.fd); s.fd = -1; }
}

// asio's socket::close(): pending operations complete with operation_aborted.
fn close(c: Context&, s: Socket&) {
    if s.fd < 0 { return; }
    cancel_fd(c, s.fd);
    forget_fd(c, s.fd);
    close(s.fd);
    s.fd = -1;
}

// ---- acceptor -----------------------------------------------------------

struct Acceptor { fd: i32 = -1 }

fn open(a: Acceptor&) -> Err {
    guard a.fd < 0 else { return Err.Busy; }
    a.fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if a.fd < 0 { return errno_to_err(last_errno()); }
    return Err.Ok;
}

// Bind to `ep` and listen. SO_REUSEADDR is on, as ituitive servers expect;
// `reuse_port` additionally lets several threads bind the same port, which
// is how Goost spreads a server over cores without shared state.
fn listen(a: Acceptor&, ep: Endpoint, backlog: i64 = 128, share_port: bool = false) -> Err {
    var e = open(a);
    if e != Err.Ok { return e; }
    var one: i32 = 1;
    setsockopt(a.fd, SOL_SOCKET, SO_REUSEADDR, one, 4);
    if share_port { setsockopt(a.fd, SOL_SOCKET, SO_REUSEPORT, one, 4); }
    var sa = SockAddrIn { .. };
    to_sockaddr(ep, sa);
    if bind(a.fd, sa, 16) != 0 {
        let err = errno_to_err(last_errno());
        close(a.fd);
        a.fd = -1;
        return err;
    }
    if listen(a.fd, backlog as i32) != 0 {
        let err = errno_to_err(last_errno());
        close(a.fd);
        a.fd = -1;
        return err;
    }
    return Err.Ok;
}

fn async_accept(c: Context&, a: Acceptor, tag: i64) -> Err {
    return start_accept(c, a.fd, tag);
}

// The accepted fd arrives in the completion's `n`.
fn socket_from_fd(fd: i64) -> Socket { return Socket { fd: fd as i32 }; }

fn accept_blocking(a: Acceptor, out: Socket&) -> Err {
    loop {
        let fd = accept4(a.fd, 0, 0, SOCK_NONBLOCK | SOCK_CLOEXEC);
        if fd >= 0 { out.fd = fd; return Err.Ok; }
        let e = last_errno();
        if e != EAGAIN && e != EINTR { return errno_to_err(e); }
        sleep_ms(0);
    }
}

fn close(a: Acceptor&) {
    if a.fd >= 0 { close(a.fd); a.fd = -1; }
}

fn close(c: Context&, a: Acceptor&) {
    if a.fd < 0 { return; }
    cancel_fd(c, a.fd);
    forget_fd(c, a.fd);
    close(a.fd);
    a.fd = -1;
}

fn local_endpoint(a: Acceptor) -> Endpoint, bool {
    var s = Socket { fd: a.fd };
    return local_endpoint(s);
}
