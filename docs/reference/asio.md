# `goost.asio` reference

Every public type and function of the `asio` module, with what it returns and
what it does with errors. There is no generated API documentation for Goose —
no Doxygen, no MRDocs — so this page is written and kept by hand from
[`libs/asio/`](https://github.com/bsandham/goost/tree/main/libs/asio/). If it disagrees with the source, the source
is right and this page is a bug.

```goose
import goost from "../goost";
import goost.asio;
```

Importing `goost.io`, `goost.net` or `goost.buffer` instead brings in one part;
all four declare `namespace asio`, so call sites never change.

## The shape of an operation

An asynchronous operation is started by a call that **returns at once** with an
immediate `Err` (`Err.Ok` means "accepted and in flight"), and finishes as an
`Event` delivered to the block passed to `run`, `run_one` or `poll`. There is no
handler object and no `std::function`: the caller supplies an `i64` tag, and the
block switches on it.

`Event` fields: `op` (`Op`), `tag` (`i64`), `fd` (`i32`), `n` (`i64`), `err` (`Err`).
For `Op.Accept`, `fd` is the *listening* socket and `n` is the accepted
descriptor — wrap it with `socket_from_fd`.

## `Err`

| member | meaning |
|---|---|
| `Ok` | no error |
| `Again` | `EAGAIN`; retry the operation |
| `InProgress` | `EINPROGRESS`; the operation is running |
| `Aborted` | cancelled by `close` or `cancel_fd` |
| `Eof` | the peer closed; `n` bytes were delivered with it |
| `Refused` | `ECONNREFUSED` |
| `Reset` | `ECONNRESET` |
| `TimedOut` | `ETIMEDOUT` |
| `NotConnected` | `ENOTCONN` |
| `AddrInUse` | `EADDRINUSE` |
| `AddrNotAvail` | `EADDRNOTAVAIL` |
| `NetUnreach` | `ENETUNREACH` |
| `HostUnreach` | `EHOSTUNREACH` |
| `BrokenPipe` | `EPIPE` |
| `NoBufferSpace` | `ENOBUFS` |
| `TooManyFiles` | `EMFILE` or `ENFILE` |
| `Invalid` | `EINVAL` |
| `Busy` | `EISCONN` or `EALREADY` |
| `NameResolution` | `getaddrinfo` failed |
| `Unknown` | anything unmapped |

Helpers: `ok(e) -> bool`, `aborted(e) -> bool`, `errno_to_err(e: i32) -> Err`,
`err_name(e) -> const u8[:]`.

## `Context`

```goose
var ctx = asio::Context { .. };
asio::init(ctx);
```

A `Context` owns one epoll descriptor. It is not thread-safe and is not meant
to be shared — scale out with one context per thread and `reuse_port`. It is a
`root struct`, so it must be the owner of anything it holds; declare it once at
top level.

For communication between context owners, see
[Pass messages between threads](../how-to/pass-messages-between-threads.md).
Goose's native queues are separate from the context's `post`/`post_defer` queue;
enqueueing a native message does not wake the reactor.

| function | what it does |
|---|---|
| `init(c: Context&) -> Err` | create the epoll set and ignore `SIGPIPE`. Idempotent. |
| `is_open(c) -> bool` | whether `init` succeeded |
| `run(block)` / `run_one(block)` / `poll(block)` | drive the reactor; `run` until there is no work, `run_one` for a single dispatch, `poll` without blocking. Each returns how many events it dispatched. |
| `stop(c)` / `restart(c)` / `stopped(c)` | leave the run loop at the next safe point |
| `work_started(c)` / `work_finished(c)` | keep `run` alive (and blocking) while work is outstanding |
| `has_work(c) -> bool` | whether `run` would block |
| `post(c, tag)` / `post_defer(c, tag)` | queue an `Op.Post` / `Op.Defer` event; both queue in FIFO order on the same queue and are delivered before epoll-ready events, so `defer` does not run after the events already ready — `Defer` is only a distinct `Op` tag for the handler to distinguish |
| `persist_interest(c)` | keep the kernel's interest armed across completions instead of `EPOLLONESHOT` + one `EPOLL_CTL_MOD` per operation. Set it before the first operation. This is where the echo benchmark's syscall count comes from. |
| `next_timeout_ms` / `drop_posts` / `refresh` / `ensure_fd` / `forget_fd` / `cancel_fd` | reactor internals; `cancel_fd` is the one callers use, and `close` calls it |

The block has the form `fn(Event)` and is inlined at the call site:

```goose
ctx.run() { ev =>
    if ev.op == asio::Op.Read && ev.err == asio::Err.Ok {
        asio::async_write(ctx, ev.fd as ..., data, next_tag);
    }
};
```

`Op` is `Accept`, `Connect`, `Read`, `Write`, `Timer`, `Post`, `Defer`.

## Endpoints

```goose
struct Endpoint { ip: u32, port: u16 }
```

`ip` is in **host byte order** as an integer — `0x7f000001` is `127.0.0.1`; `to_sockaddr` byte-swaps it into kernel layout.

| function | what it does |
|---|---|
| `make_endpoint(ip, port) -> Endpoint` | build one directly |
| `make_address4(text, port) -> Endpoint, bool` | parse `"127.0.0.1"`; the bool is false when the text is not a dotted quad |
| `format(out: u8[>..]&, ep)` | append `a.b.c.d:port` to a builder |
| `resolve(host, port, out: Endpoint[>..]&) -> Err` | `getaddrinfo`, **blocking**, IPv4 only; appends every address found to `out` |
| `to_sockaddr(ep, out: SockAddrIn&)` / `from_sockaddr(a) -> Endpoint` | the kernel-layout conversions |

Synchronous DNS is a deliberate limit, not an oversight: `getaddrinfo` may
block, and a context is one thread. See [what is missing](../explanation/asio-design.md).

## `Socket`

```goose
struct Socket { fd: i32 = -1 }
```

A socket is an fd and nothing else. It is not reference counted and it is not
closed for you; every socket is closed by exactly one explicit `close`.

| function | what it does |
|---|---|
| `open(s: Socket&) -> Err` | create a TCP socket, non-blocking and close-on-exec |
| `is_open(s) -> bool`, `native(s) -> i32` | state and the raw descriptor |
| `set_option(s, level, name, value) -> Err` | `setsockopt` |
| `no_delay(s, on)` / `keep_alive(s, on)` / `reuse_address(s, on)` / `reuse_port(s, on)` | the four options worth naming |
| `local_endpoint(s)` / `remote_endpoint(s) -> Endpoint, bool` | the bool is false on failure |
| `connect(s, ep) -> Err` | **blocking**, with no timeout of its own — it blocks until the kernel times out. Used by tests and clients; servers use `async_accept`. |
| `connect_async(c, s, ep, tag) -> Err` | in flight; reported as `Op.Connect` |
| `async_read_some(c, s, buf, tag)` / `async_read(c, s, buf, tag)` | read at least one byte / fill `buf`; `Op.Read` |
| `async_write_some(c, s, data, tag)` / `async_write(c, s, data, tag)` | write what fits / write all of it; `Op.Write` |
| `read_some_blocking(s, buf) -> i64` | one `recv`; returns bytes or a negative errno |
| `write_all_blocking(s, data) -> i64` | loops until all of `data` is written |
| `shutdown_both(s)` | `shutdown(SHUT_RDWR)`; the peer sees `Eof` |
| `close(s)` / `close(c, s)` | the plain form closes the fd; the context form also cancels and **delivers** any pending operation as `Err.Aborted` |
| `socket_from_fd(fd) -> Socket` | wrap a descriptor you were handed (the `n` of an `Op.Accept`) |

Only one read and one write may be outstanding per socket — the two directions
are independent and a socket may have one of each.

The `buf` argument of an async read must stay alive and unmoved until the
completion arrives. That is why `FlatBuffer` lives in the context's owner, not
on the stack of a handler.

## `Acceptor`

```goose
var acc = asio::Acceptor { .. };
asio::listen(acc, asio::make_endpoint(0x7f000001, 8080), 128);
asio::async_accept(ctx, acc, tag);
```

| function | what it does |
|---|---|
| `open(a: Acceptor&) -> Err` | create the listening socket |
| `listen(a, ep, backlog = 128, share_port = false) -> Err` | bind and listen; `share_port` sets `SO_REUSEPORT`, which is how you run one accept loop per thread |
| `async_accept(c, a, tag) -> Err` | `Op.Accept`; the accepted fd arrives in `n` |
| `accept_blocking(a, out: Socket&) -> Err` | one blocking accept |
| `local_endpoint(a) -> Endpoint, bool` | the bound address. After `listen(..., port 0)` this is how you learn the port the kernel chose. |
| `close(a)` / `close(c, a)` | as for sockets |

## `FlatBuffer`

```goose
struct FlatBuffer {
    data: u8[..BUFFER_CAP] = [],    // BUFFER_CAP = 4096
    rd: i64 = 0,
}
```

A fixed-capacity session buffer: a declared `u8[..BUFFER_CAP]`, a read cursor,
and framing helpers that keep the parser copying nothing. Unread bytes are
`data[rd..]`.

| function | what it does |
|---|---|
| `size(b) -> i64` | unread bytes |
| `capacity(b) -> i64` | `BUFFER_CAP` |
| `full(b) -> bool` | `data` is at capacity |
| `view(b) -> const u8[:]` | the unread bytes, no copy |
| `compact(b)` | move unread bytes to the front, drop the consumed prefix |
| `clear(b)` | forget everything |
| `consume(b, n)` | advance the read cursor; clears the buffer when it reaches the end |
| `append(b, bytes) -> bool` | append, compacting first if needed; false when it will not fit |
| `prepare(b, n) -> u8[:]` | the region to read `n` more bytes into |
| `commit(b, old, got)` | keep `got` of the bytes `prepare` reserved |
| `find(b, needle) -> i64` | first occurrence **as an offset from the read cursor**, or -1 |

Typical loop: `let old = b.data.len; let n = read(b.prepare(b, 4096)); b.commit(b, old, n);`
then parse `b.view(b)`.

The eager zeroing of the declared capacity is the one measurement Goost loses
on — 33 KiB per idle connection at a 32 KiB capacity. See
[benchmarks](../explanation/asio-benchmarks.md).

## `Timer`

```goose
var t = asio::make_timer(ctx);
asio::expires_after(t, 250);        // ms
asio::async_wait(ctx, t, tag);
```

| function | what it does |
|---|---|
| `make_timer(c) -> Timer` | register a timer with the context |
| `expires_after(t&, ms)` / `expires_at(t&, ns)` | set the deadline (relative ms / absolute ns) |
| `async_wait(c, t, tag) -> Err` | `Op.Timer` |
| `cancel_timer(c, t)` | cancel a pending wait; it completes as `Err.Aborted` |

`Timer` holds only `{ id, deadline }`; the pending entries live in the
context's own heap-ordered array.

## Tags

`TAG_ACCEPT`, `TAG_CONNECT`, `TAG_READ`, `TAG_WRITE`, `TAG_TIMER` are the
conventional `i64` values. They exist to keep small programs readable; any
`i64` works, and a program with several sessions usually encodes the session
slot in the tag.

## The C in this library

`libs/asio/src/goost_native.c` is 61 lines and is named in `goost.build`. It
exists for three things Goose cannot express itself: `errno` (thread-local, so
it needs a call), `getaddrinfo` (allocates a linked list Goose cannot walk, so
it is flattened here), and `SIGPIPE` (must be ignored before the first `send`).
No other library in this repository has C.
