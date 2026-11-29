# Goost

Boost.Asio and Boost.Beast reimplemented in
[Goose](https://github.com/aardappel/goose), the memory-safe systems language
with no heap, no garbage collector and no lifetime annotations.

The repository is laid out the way Boost lays out its repositories: one
package, a `libs/` directory holding one subtree per library, and each library
owning its sources, its tests, its examples, its benchmarks and its
documentation. The Goose package is `goost`; the three libraries it provides are
the modules `asio`, `beast` and `pool`.

```goose
import goost from "../goost";     // or "github.com/bsandham/goost@main"
import goost.asio;
import goost.beast;

var ctx = asio::Context { .. };
asio::init(ctx);
...
let req, res = beast::parse_request_head(buf[..used]);
```

| library | module | state | docs |
|---|---|---|---|
| `asio` | `import goost.asio;` | reactor, timers, sockets, acceptors, buffers; benchmarks vs Boost.Asio | [`libs/asio/doc/`](libs/asio/doc/) |
| `beast` | `import goost.beast;` | HTTP/1.1 heads and parsing, chunked, WebSocket handshake and frames; benchmarks vs Boost.Beast | [`libs/beast/doc/`](libs/beast/doc/) |
| `pool` | `import goost.pool;` | batch replacement over the standard library's `slot_pool`; measured against four Boost 1.92 pools | [`libs/pool/doc/`](libs/pool/doc/) |

All three are works in progress; the APIs are small and covered by tests, but
TLS, HTTP/2, `permessage-deflate`, `io_uring` and a portable reactor are not
there yet. See "What is missing" below.

## Layout

Boost's mapping, adapted to what a Goose package is (a directory with one
entry file, its other modules beside it, and possibly C):

```
goost/
  goost.goose          the package entry (every package has one)
  goost.build          the package sidecar: the C of the whole package
  asio.goose           the `asio` module a program imports
  beast.goose          the `beast` module a program imports
  io.goose net.goose buffer.goose common.goose     asio's parts, each importable alone
  http.goose websocket.goose sha1.goose            beast's parts, each importable alone
  pool.goose                                       pool's front (one file)
  libs/
    README.md          how the libs/ trees are organised
    asio/
      README.md
      common.goose io.goose net.goose buffer.goose  the library (Boost's include/)
      src/goost_native.c                            its C
      test/                                           test_*.goose, run by test/run.sh
      example/                                        runnable programs
      bench/                                          the Boost.Asio comparison
      doc/design.md doc/benchmarks.md
    beast/
      README.md
      sha1.goose http.goose websocket.goose
      test/ example/ bench/ doc/
    pool/
      README.md
      batch.goose
      test/ example/ bench/ doc/
  test/run.sh          runs every test of every library
```

Two differences from Boost are Goose's, not choices:

* **A package is one directory and a program can hold only one version of it**,
  so `asio` and `beast` are two *modules* of one package rather than two
  packages in one repository. A second package would need a second repository.
* **Goose finds a package's modules in the package root**, so each library has
  a small module file at the root (`asio.goose`, `http.goose`, …) that imports
  the implementation under `libs/<lib>/`. That file is the library's public
  front, the way `boost/asio.hpp` is an umbrella header; the code, tests,
  examples and docs all live in the library's subtree.

`goost.build` is the one place that lists C, because Goose has one sidecar per
package. It names `libs/asio/src/goost_native.c` — the ~70 lines of libc facts
(`errno`, `getaddrinfo`, `SIGPIPE`) that Goose cannot express itself. `beast`
has no C at all.

## Working on this repository

Needs the [Goose compiler](https://github.com/aardappel/goose) — the last
release used here is the one in `~/python/goose/build/goose`, and any recent
`goose` on `PATH` works too. Boost is needed only by the benchmarks, for the
C++ side.

```sh
export GOOSE=~/python/goose/build/goose        # if not on PATH
export BOOST_INCLUDE=/usr/include              # Boost headers, for the benchmarks

./test/run.sh                                  # every library's tests

goose build libs/asio/example/echo_server.goose
goose build libs/beast/example/http_server.goose
goose run   libs/beast/example/ws_echo.goose

python3 libs/asio/bench/run.py --reps 3        # vs Boost.Asio
python3 libs/beast/bench/run_beast.py --reps 3 # vs Boost.Beast
python3 libs/beast/bench/micro.py --processes 9  # ns/call for the hot paths
```

Test programs are root files: they import the package with a path relative to
themselves (`import goost from "../../..";`), so they build from anywhere.

## Results so far

Echo server, one thread, same load generator for both sides
([`libs/asio/doc/benchmarks.md`](libs/asio/doc/benchmarks.md)):

| server | ping-pong rps | 1-conn rps | p50 µs | peak RSS |
|---|---|---|---|---|
| Goost asio | **81,397** | 33,159 | 27.8 | 2.8 MB |
| Boost.Asio | 75,763 | 33,307 | 27.9 | 3.6 MB |
| raw epoll (the floor) | 80,926 | 33,708 | 27.7 | 4.8 MB |

HTTP/1.1 and WebSocket, one thread, same generator for both sides
([`libs/beast/doc/beast.md`](libs/beast/doc/beast.md)):

| server | HTTP req/s | HTTP p50 | WS frames/s | WS p50 | peak RSS | binary |
|---|---|---|---|---|---|---|
| Goost beast | **80,731** | **28.6 µs** | **82,358** | **27.9 µs** | 1.9 MB | 117 KB |
| Boost.Beast | 56,504 | 31.6 µs | 65,517 | 29.1 µs | 4.4 MB | 1,012 KB |

Goost is at the syscall floor on the echo workload (within 1 % of a raw epoll
server) and ahead on HTTP and WebSocket because parsing happens in place and a
session writes into a buffer it already owns, where Beast allocates per
request. The one clear loss is eager zeroing of declared buffers: 33 KiB per
idle connection at a 32 KiB declared capacity against Asio's 4.7 KiB.

## What is missing

* `asio`: no TLS, no `io_uring`, no kqueue/IOCP, no per-operation cancellation
  tokens, no coroutines, synchronous DNS.
* `beast`: no TLS, no HTTP/2, no `permessage-deflate`, no fragmented-message
  reassembly (frames are echoed, which reassembles at the peer), 24 fields per
  head, bodies bounded by the session buffer.
* Housekeeping: no CI, no `LICENSE` file yet, no release tags.
