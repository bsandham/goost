// The asio library of the goost package: shared definitions.
//
// The library is POSIX/Linux: its reactor is epoll(7) and its sockets are
// non-blocking fd's, the same mechanism Boost.Asio's Linux backend uses.
// Everything above the system-call boundary is Goose, and because Goose has
// no shared mutable memory, an io_context owns one thread's worth of state
// and is never shared: the "one io_context per thread" Asio pattern is the
// only one Goost needs, and strands and mutexes disappear.
//
// This file holds what the modules share: error codes and their errno
// mapping, the constants of the system-call interface, and byte-order and
// clock helpers.

namespace asio;
import os;

// A completion's error. `Ok` is success; `Again` and `InProgress` are
// internal (they mean "the kernel would block") and are never delivered to
// a handler; `Aborted` is what a cancelled operation reports, as
// asio::error::operation_aborted does.
enum Err {
    Ok,
    Again,
    InProgress,
    Aborted,
    Eof,
    Refused,
    Reset,
    TimedOut,
    NotConnected,
    AddrInUse,
    AddrNotAvail,
    NetUnreach,
    HostUnreach,
    BrokenPipe,
    NoBufferSpace,
    TooManyFiles,
    Invalid,
    Busy,
    NameResolution,
    Unknown,
}

fn ok(e: Err) -> bool { e == Err.Ok }
fn aborted(e: Err) -> bool { e == Err.Aborted }

// The Linux errno values the socket layer can produce. The mapping lives
// here rather than in a header so a completion's error is a one-byte enum.
let EINTR: i32 = 4;
let EAGAIN: i32 = 11;
let ENOMEM: i32 = 12;
let EINVAL: i32 = 22;
let ENFILE: i32 = 23;
let EMFILE: i32 = 24;
let EPIPE: i32 = 32;
let EADDRINUSE: i32 = 98;
let EADDRNOTAVAIL: i32 = 99;
let ENETUNREACH: i32 = 101;
let ECONNRESET: i32 = 104;
let ENOBUFS: i32 = 105;
let EISCONN: i32 = 106;
let ENOTCONN: i32 = 107;
let ETIMEDOUT: i32 = 110;
let ECONNREFUSED: i32 = 111;
let EHOSTUNREACH: i32 = 113;
let EINPROGRESS: i32 = 115;
let EALREADY: i32 = 114;

fn errno_to_err(e: i32) -> Err {
    match e {
        0 => Err.Ok,
        EAGAIN => Err.Again,
        EINPROGRESS => Err.InProgress,
        EALREADY => Err.Busy,
        EISCONN => Err.Ok,
        ECONNREFUSED => Err.Refused,
        ECONNRESET => Err.Reset,
        ETIMEDOUT => Err.TimedOut,
        ENOTCONN => Err.NotConnected,
        EADDRINUSE => Err.AddrInUse,
        EADDRNOTAVAIL => Err.AddrNotAvail,
        ENETUNREACH => Err.NetUnreach,
        EHOSTUNREACH => Err.HostUnreach,
        EPIPE => Err.BrokenPipe,
        ENOBUFS, ENOMEM => Err.NoBufferSpace,
        EMFILE, ENFILE => Err.TooManyFiles,
        EINVAL => Err.Invalid,
        _ => Err.Unknown,
    }
}

fn err_name(e: Err) -> const u8[:] {
    match e {
        Ok => "ok",
        Again => "again",
        InProgress => "in progress",
        Aborted => "operation aborted",
        Eof => "end of file",
        Refused => "connection refused",
        Reset => "connection reset",
        TimedOut => "timed out",
        NotConnected => "not connected",
        AddrInUse => "address in use",
        AddrNotAvail => "address not available",
        NetUnreach => "network unreachable",
        HostUnreach => "host unreachable",
        BrokenPipe => "broken pipe",
        NoBufferSpace => "no buffer space",
        TooManyFiles => "too many open files",
        Invalid => "invalid argument",
        Busy => "already busy",
        NameResolution => "name resolution failed",
        Unknown => "unknown error",
    }
}

// Socket and epoll constants of the Linux ABI.
let AF_INET: i32 = 2;
let SOCK_STREAM: i32 = 1;
let SOCK_NONBLOCK: i32 = 0x800;
let SOCK_CLOEXEC: i32 = 0x80000;
let SOL_SOCKET: i32 = 1;
let SO_REUSEADDR: i32 = 2;
let SO_ERROR: i32 = 4;
let SO_KEEPALIVE: i32 = 9;
let SO_REUSEPORT: i32 = 15;
let IPPROTO_TCP: i32 = 6;
let TCP_NODELAY: i32 = 1;
let MSG_NOSIGNAL: i32 = 0x4000;
let SHUT_RDWR: i32 = 2;

let EPOLLIN: u32 = 0x001;
let EPOLLOUT: u32 = 0x004;
let EPOLLERR: u32 = 0x008;
let EPOLLHUP: u32 = 0x010;
let EPOLLRDHUP: u32 = 0x2000;
let EPOLL_CTL_ADD: i32 = 1;
let EPOLL_CTL_DEL: i32 = 2;
let EPOLL_CTL_MOD: i32 = 3;
let EPOLL_CLOEXEC: i32 = 0x80000;
let EPOLLONESHOT: u32 = 0x40000000;

// ---- system calls -------------------------------------------------------
// Bound by name from libc, as the standard library's os module binds the
// runtime's file helpers; goost.build maps "c" to the platform's libc.

extern "c" {
    fn socket(domain: i32, kind: i32, protocol: i32) -> i32;
    fn bind(fd: i32, addr: SockAddrIn&, len: u32) -> i32;
    fn listen(fd: i32, backlog: i32) -> i32;
    fn accept4(fd: i32, addr: u64, len: u64, flags: i32) -> i32;
    fn connect(fd: i32, addr: SockAddrIn&, len: u32) -> i32;
    fn shutdown(fd: i32, how: i32) -> i32;
    fn close(fd: i32) -> i32;
    fn recv(fd: i32, buf: u8&, n: i64, flags: i32) -> i64;
    fn send(fd: i32, buf: const u8&, n: i64, flags: i32) -> i64;
    fn setsockopt(fd: i32, level: i32, name: i32, val: i32&, len: u32) -> i32;
    fn getsockopt(fd: i32, level: i32, name: i32, val: i32&, len: u32&) -> i32;
    fn getsockname(fd: i32, addr: SockAddrIn&, len: u32&) -> i32;
    fn getpeername(fd: i32, addr: SockAddrIn&, len: u32&) -> i32;
    fn fcntl(fd: i32, cmd: i32, arg: i32) -> i32;
    fn epoll_create1(flags: i32) -> i32;
    fn epoll_ctl(epfd: i32, op: i32, fd: i32, ev: EpollEvent&) -> i32;
    fn epoll_wait(epfd: i32, evs: EpollEvent&, maxev: i32, timeout: i32) -> i32;
}

// The package's own C, src/goost_native.c: plain extern fns, linked with
// the program, not looked up in a shared library by name.
extern fn gs_goost_errno() -> i32;
extern fn gs_goost_resolve4(host: const u8&, hostlen: i64, port: i32, out: u32&, maxout: i32) -> i32;
extern fn gs_goost_ignore_sigpipe() -> i32;
extern fn gs_goost_set_nonblock(fd: i32) -> i32;

// sockaddr_in: the 16-byte IPv4 address the socket calls take.
struct SockAddrIn { family: u16, port: u16, addr: u32, zero: u64 }

// epoll_event is 12 bytes packed on x86-64: the events mask, then the
// user word. Goost packs structs, so this matches the kernel ABI with no
// padding.
struct EpollEvent { events: u32, data: u64 }

// Ready-made tags for the common one-session programs; a server with many
// sessions uses the session's index instead, since the tag is what tells a
// completion apart.
let TAG_ACCEPT: i64 = 1;
let TAG_CONNECT: i64 = 2;
let TAG_READ: i64 = 3;
let TAG_WRITE: i64 = 4;
let TAG_TIMER: i64 = 5;

// Monotonic nanoseconds, the clock timers are ordered by.
fn now_ns() -> i64 { return clock_ns(); }

fn bswap16(v: u16) -> u16 { return (v >> 8) | (v << 8); }

fn ignore_sigpipe() { gs_goost_ignore_sigpipe(); }

fn last_errno() -> i32 { return gs_goost_errno(); }
