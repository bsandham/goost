# asio

An asio-shaped asynchronous I/O library for Goose: an `io_context` over
`epoll(7)`, multi-connection sockets and acceptors with
`async_accept` / `async_connect` / `async_read[_some]` / `async_write[_some]`,
a `steady_timer`, `post`/`defer`, and endpoint and name-resolution helpers.

```goose
import goost from "../../..";     // a path import in the package's own code
import goost.asio;

var ctx = asio::Context { .. };
asio::init(ctx);
var acc = asio::Acceptor { .. };
asio::listen(acc, asio::make_endpoint(0x7f000001, 8080), 128);
asio::async_accept(ctx, acc, 1);
ctx.run() { ev => ... };
```

| file | what it is |
|---|---|
| `libs/asio/common.goose` | `Err`, errno mapping, socket constants, syscall declarations, `EpollEvent`/`sockaddr_in` layouts, clock and byte-order helpers |
| `libs/asio/io.goose` | the reactor: read/write/accept/connect slots, timers, `post`, `run`/`run_one`/`poll`, cancellation, `persist_interest` |
| `libs/asio/net.goose` | `Endpoint`, `Socket`, `Acceptor`, `resolve`, blocking helpers |
| `libs/asio/buffer.goose` | `FlatBuffer`: fixed-capacity session buffer with framing helpers |
| `libs/asio/src/goost_native.c` | errno, getaddrinfo, SIGPIPE — the only C |

The shape of the design — tags instead of handlers, one context per thread,
session slots instead of `shared_ptr`, one `EPOLL_CTL_MOD` per operation — is
in [`docs/explanation/asio-design.md`](../../docs/explanation/asio-design.md), together with what is missing. The
measurements against Boost.Asio and a hand-written epoll server, including the
memory-per-connection loss and where the remaining overhead is, are in
[`docs/explanation/asio-benchmarks.md`](../../docs/explanation/asio-benchmarks.md).

The API — every type and function, with what it returns and what it does with
errors — is [`docs/reference/asio.md`](../../docs/reference/asio.md).

Run it: `goose build libs/asio/example/echo_server.goose`, then
`libs/asio/example/echo_server 9100 1`.

For messages between threads, use Goose's native bounded queues. The
[message-passing guide](../../docs/how-to/pass-messages-between-threads.md)
covers backpressure, memory ownership and use alongside a reactor. Build and
run `libs/asio/example/message_queue.goose` for a producer/consumer example.
