# Goost

[![CI](https://github.com/bsandham/goost/actions/workflows/ci.yml/badge.svg)](https://github.com/bsandham/goost/actions/workflows/ci.yml)
[![Docs](https://github.com/bsandham/goost/actions/workflows/docs.yml/badge.svg)](https://bsandham.github.io/goost/)
[![License: BSL-1.0](https://img.shields.io/badge/license-BSL--1.0-blue.svg)](LICENSE)

Boost.Asio and Boost.Beast reimplemented in
[Goose](https://github.com/aardappel/goose) — the memory-safe systems language
with no heap, no garbage collector and no lifetime annotations.

Three libraries, one package, no allocator anywhere in them:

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

## Try it

```sh
git clone https://github.com/bsandham/goost && cd goost
./test/run.sh                              # every library's tests
goose build libs/asio/example/echo_server.goose
libs/asio/example/echo_server 9100 1       # then: printf 'hi\n' | nc -q1 127.0.0.1 9100
```

You need a [Goose compiler](https://github.com/aardappel/goose) on `PATH`. The
[dev container](.devcontainer) builds one for you; the tutorial walks through it
by hand: **[Getting started](docs/tutorials/getting-started.md)**.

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

Goost is within 1 % of a raw `epoll` server on the echo workload, and ahead on
HTTP and WebSocket because parsing happens in place and a session writes into a
buffer it already owns, where Beast allocates per request. The one clear loss is
eager zeroing of declared buffers: 33 KiB per idle connection at a 32 KiB
declared capacity, against Asio's 4.7 KiB. Both are in
[the asio benchmarks](docs/explanation/asio-benchmarks.md), loss included.

## Documentation

| | |
|---|---|
| **Tutorial** | [Getting started](docs/tutorials/getting-started.md) |
| **How-to** | [Run the benchmarks](docs/how-to/run-the-benchmarks.md) · [Add a library](docs/how-to/add-a-library.md) |
| **Reference** | [asio](docs/reference/asio.md) · [beast](docs/reference/beast.md) · [pool](docs/reference/pool.md) · [repository layout](docs/reference/layout.md) |
| **Explanation** | [asio design](docs/explanation/asio-design.md) · [beast](docs/explanation/beast.md) · [pool batch](docs/explanation/pool-batch.md) |

The same pages, rendered with search:
**<https://bsandham.github.io/goost/>**

## What is not there

Said plainly, because it is the first thing you need to know:

- `asio`: no TLS, no `io_uring`, no kqueue/IOCP, no per-operation cancellation
  tokens, no coroutines, synchronous DNS only.
- `beast`: no TLS, no HTTP/2, no `permessage-deflate`, no fragmented-message
  reassembly, 24 fields per head, bodies bounded by the session buffer.
- One platform: the reactor is Linux `epoll`. Nothing else has been built.

Contributions are welcome, including the ones above — see
[CONTRIBUTING.md](CONTRIBUTING.md) for the ground rules and for what "done"
means here. Licensed under [BSL-1.0](LICENSE), the same as Boost.
