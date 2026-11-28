# Goost: asio

Boost.Asio reimplemented in [Goose](https://github.com/aardappel/goose), the
memory-safe systems language with no heap, no garbage collector and no
lifetime annotations.

The repository is the `goost` package; the library it provides is the `asio`
module (`import goost.asio;`, namespace `asio`). Goost's asio is an
asio-shaped asynchronous I/O library: an `io_context` over
`epoll(7)`, multi-connection `ip::tcp::socket` and `tcp::acceptor` types with
`async_accept` / `async_connect` / `async_read[_some]` / `async_write[_some]`,
a `steady_timer`, `post`/`defer`, and endpoint and name-resolution helpers.
Everything above the system-call boundary is Goose. Three libc facts — `errno`,
`getaddrinfo` and `SIGPIPE` — live in a ~70-line C sidecar.

```goose
import goost from "github.com/bsandham/goost@v0.1.0";   // or "../goost"
import goost.asio;             // the whole library; or goost.io / goost.net

fn main() {
    var ctx = asio::Context { .. };
    asio::init(ctx);

    var acc = asio::Acceptor { .. };
    asio::listen(acc, asio::make_endpoint(0x7f000001, 8080), 128);
    asio::async_accept(ctx, acc, 1);

    var sock = asio::Socket { .. };
    var buf: u8[4096] = [0; 4096];

    ctx.run() { ev =>
        match ev.op {
            Accept => {
                sock = asio::socket_from_fd(ev.n);
                asio::async_read_some(ctx, sock, buf[..], 2);
            },
            Read => asio::async_write(ctx, sock, buf[..ev.n], 3),
            Write => asio::async_read_some(ctx, sock, buf[..], 2),
            _ => {},
        }
    };
}
```

## What maps to what

| Boost.Asio | Goost | Why |
|---|---|---|
| `io_context` | `asio::Context` (a `root struct`) | one per thread, epoll reactor, timers and post queues inside |
| `io_context::run()` | `ctx.run() { ev => ... }` | the block is inlined into the loop; nothing type-erased |
| handler lambda / `std::function` | the run block, plus the completion's `tag` | Goose has no closures and cannot store function values |
| `shared_ptr<Session>` + `enable_shared_from_this` | session slot index in a caller-owned table | no reference counting, no atomic ops on the hot path |
| `asio::strand` | not needed | a context belongs to one thread; its handlers are already serialized |
| `steady_timer` | `asio::Timer` + min-heap in the context | `expires_after`, `async_wait`, `cancel` → Aborted |
| `ip::tcp::socket` | `asio::Socket` (an fd) | non-blocking, `SOCK_CLOEXEC`, no executor inside |
| `ip::tcp::acceptor` | `asio::Acceptor` | `listen` with `SO_REUSEADDR`, optional `SO_REUSEPORT` |
| `async_accept` | `async_accept(ctx, acc, tag)` | accepted fd arrives in the completion's `n` |
| `async_read` / `async_read_some` | `asio::async_read` / `async_read_some` | completion: bytes in `n`, `Err` on failure |
| `async_write` / `async_write_some` | `asio::async_write` / `async_write_some` | first send happens inline; EAGAIN arms EPOLLOUT |
| `ip::tcp::resolver` | `asio::resolve` | synchronous `getaddrinfo` through the C shim |
| `asio::streambuf` | `asio::FlatBuffer` | fixed capacity, inline, no allocation |
| `error_code` | `asio::Err` (one byte) | errno mapped at the boundary |
| `thread_pool` | `thread_spawn` + one context per thread + `SO_REUSEPORT` | no shared memory, so no jobs to hand around |

## Design in one paragraph

An operation is registered against a descriptor with a *tag*: the caller's
identifier — a session index, usually — and an interest mask. When epoll
reports readiness the reactor performs the syscall, queues a `Event`, and the
run block dispatches it. Descriptors are registered once with
`EPOLLONESHOT` and re-armed with a single `EPOLL_CTL_MOD` per operation,
the same scheme as asio's `epoll_reactor`. Completions are always queued, never
delivered from inside the operation that completed, so handlers cannot run
re-entrantly — asio's guarantee, kept. Buffers are caller-owned; closing a
socket through its context cancels pending operations with `Err.Aborted`.

## Layout

```
goost.goose     package entry: imports the library module
asio.goose      the `asio` module: overview, version, module imports
common.goose    Err/errno mapping, socket constants, syscall declarations,
                EpollEvent/sockaddr_in layouts, clock and byte-order helpers
io.goose        Context: epoll reactor, read/write/accept/connect slots,
                timer min-heap, post/defer, run/run_one/poll, cancellation
net.goose       Endpoint, Socket, Acceptor, resolve, blocking helpers
buffer.goose    FlatBuffer: fixed-capacity session buffer with framing helpers
src/goost_native.c   errno, getaddrinfo, SIGPIPE (the only C)
examples/       echo_async, echo_server (single/multi-threaded), ticker, http_client
test/           assert-based tests, run with test/run.sh
bench/          Goost vs Boost.Asio vs raw epoll (see docs/benchmarks.md)
```

## Measured against Boost.Asio

Same echo server, same 32 KiB session buffer, same one-shot epoll scheme,
driven by one plain-C++ load generator (`docs/benchmarks.md`, WSL2 on an
i5-13420H, medians of three 4-second runs):

| server | ping-pong rps | 1-conn rps | p50 µs | stream MiB/s | peak RSS |
|---|---|---|---|---|---|
| Goost, 1 thread | 81,397 | 33,159 | 27.8 | 2,825 | 2.8 MB |
| Goost, 4 threads | 93,954 | 32,157 | 27.8 | 2,793 | 3.5 MB |
| Asio, 1 thread | 75,763 | 33,307 | 27.9 | 2,712 | 3.6 MB |
| Asio, 4 threads | 92,886 | 32,045 | 28.2 | 2,831 | 3.9 MB |
| raw epoll, 1 thread | 80,926 | 33,708 | 27.7 | 2,795 | 4.8 MB |

Throughput is at the syscall floor: Goost matches a hand-written epoll server
and is 7 % ahead of Asio on the single-threaded ping-pong (1 % on four
threads), with equal latency, streaming and server CPU time. The one clear
loss is memory per idle connection (33 KiB vs 4.7 KiB at 32 KiB declared
capacity), because Goose zeroes the buffer a session declares while C++ only
faults the pages that are touched. Absolute numbers move with the WSL2 host;
compare within a table. Full analysis, including the costs of losing closures
and coroutines: `docs/benchmarks.md`.

## Building and running

Goose's compiler is needed to build programs; see the
[Goose repository](https://github.com/aardappel/goose). Goost itself needs no
build step — a program that imports it compiles the C shim once per toolchain.

```sh
goose build examples/echo_server.goose
examples/echo_server 9100 1     # one reactor thread
examples/echo_server 9100 4     # four threads, SO_REUSEPORT
test/run.sh
python3 bench/run.py            # needs Boost headers for the asio side
```

The library targets Linux/`epoll`; the mapping to kqueue or IOCP would live in
`io.goose` and the C shim, with `net.goose` unchanged.

Design notes, including what each Asio abstraction became and where Goost is
weaker by construction: `docs/design.md`.
