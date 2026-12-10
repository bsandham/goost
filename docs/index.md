# Goost

[![CI](https://github.com/bsandham/goost/actions/workflows/ci.yml/badge.svg)](https://github.com/bsandham/goost/actions/workflows/ci.yml)

Boost.Asio and Boost.Beast reimplemented in
[Goose](https://github.com/aardappel/goose) — the memory-safe systems language
with no heap, no garbage collector and no lifetime annotations. One package,
three libraries, and no allocator anywhere in them.

| library | module | what it is |
|---|---|---|
| `asio` | `import goost.asio;` | reactor over `epoll`, timers, sockets, acceptors, session buffers |
| `beast` | `import goost.beast;` | HTTP/1.1 heads parsed in place, chunked, WebSocket handshake and frames |
| `pool` | `import goost.pool;` | batch payload replacement on the standard library's `slot_pool` |

```goose
import goost from "../goost";
import goost.asio;
import goost.beast;

var ctx = asio::Context { .. };
asio::init(ctx);
let req, res = beast::parse_request_head(buf[..used]);
```

## Start here

<div class="grid cards" markdown>

- **[Getting started](tutorials/getting-started.md)** — build the compiler, run
  the tests, stand up a server you can talk to. Fifteen minutes.
- **[asio reference](reference/asio.md)** — every type and function, with what
  it does with errors.
- **[asio design](explanation/asio-design.md)** — why a completion carries an
  `i64` tag instead of a handler, and why there are no strands.
- **[Pass messages between threads](how-to/pass-messages-between-threads.md)** —
  native bounded queues, backpressure and a runnable producer/consumer example.

</div>

## Measured, not claimed

Echo server, one thread, the same load generator on both sides:

| server | ping-pong rps | p50 µs | peak RSS |
|---|---|---|---|
| Goost `asio` | **81,397** | 27.8 | 2.8 MB |
| Boost.Asio | 75,763 | 27.9 | 3.6 MB |
| raw epoll (the floor) | 80,926 | 27.7 | 4.8 MB |

HTTP/1.1 and WebSocket, one thread, the same generator on both sides:

| server | HTTP req/s | HTTP p50 | WS frames/s | peak RSS | binary |
|---|---|---|---|---|---|
| Goost `beast` | **80,731** | **28.6 µs** | **82,358** | 1.9 MB | 117 KB |
| Boost.Beast | 56,504 | 31.6 µs | 65,517 | 4.4 MB | 1,012 KB |

Within 1 % of a raw `epoll` server on the echo workload, and ahead on HTTP and
WebSocket because parsing happens in place and a session writes into a buffer it
already owns, where Beast allocates per request. The one clear loss is eager
zeroing of declared buffers: 33 KiB per idle connection at a 32 KiB declared
capacity, against Asio's 4.7 KiB. Both are in
[the asio benchmarks](explanation/asio-benchmarks.md), loss included.

## What is not there

Said plainly, because it is the first thing you need to know before adopting
anything:

- `asio`: no TLS, no `io_uring`, no kqueue/IOCP, no per-operation cancellation
  tokens, no coroutines, synchronous DNS only.
- `beast`: no TLS, no HTTP/2, no `permessage-deflate`, no fragmented-message
  reassembly, 24 fields per head, bodies bounded by the session buffer.
- One platform: the reactor is Linux `epoll`. Nothing else has been built.

The full list, with the reason for each one, is in
[known gaps](explanation/asio-design.md#6-known-gaps).
