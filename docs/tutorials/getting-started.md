# Getting started

You will build the Goose compiler, run the test suite, and stand up an echo
server you can talk to. Budget fifteen minutes, most of it the compiler build.

## 1. Get a Goose compiler

Goost is a Goose package, so the first thing you need is `goose`. Any recent
one works; the last release used by this repository is the one at
`~/python/goose/build/goose` on the author's machine.

```sh
git clone https://github.com/aardappel/goose
cd goose
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release
export PATH="$PWD/build:$PATH"
goose --version
```

This needs CMake 3.27+, a C++20 compiler (clang, gcc or MSVC) and Python. It
does **not** need `-DGOOSE_BUILTIN_LIBS=all`: that pulls in the gfx and physics
packages and their system dependencies, and Goost uses neither.

Keep that clone **outside** the Goost directory. A Goose checkout sitting inside
a Goose package is scanned as part of the package, so its standard library's
extern functions end up in Goost's generated symbol table and the C build fails
with `void zlib.Version(void);` and similar. It is the one non-obvious way to
break this repository, and it looks like a compiler bug until you move the
directory.

If you would rather not build anything, the
[dev container](https://github.com/bsandham/goost/tree/main/.devcontainer) does
all of the above on open.

## 2. Clone and test

```sh
git clone https://github.com/bsandham/goost
cd goost
./test/run.sh
```

```
asio/test_address        address ok
asio/test_buffer         buffer ok
asio/test_errors         errors ok
asio/test_io             io ok
asio/test_timer          timer ok
beast/test_http          http ok
beast/test_websocket     websocket ok
pool/test_pool           pool ok: 64 slots, ...
```

`test/run.sh` finds `goose` on `PATH`, or takes the path to a compiler as its
first argument: `./test/run.sh ~/python/goose/build/goose`. Each test asserts
its own behaviour and prints one line, so a failure names the library and the
file. If you see `FAIL`, run that one file directly — `goose run
libs/asio/test/test_io.goose` — and the failing assertion prints with its line
number.

## 3. Run a server

Build and start the echo server. The arguments are the port and the number of
threads, each with its own context and `SO_REUSEPORT`:

```sh
goose build libs/asio/example/echo_server.goose
libs/asio/example/echo_server 9100 1
```

In another terminal, send it something:

```sh
printf 'hello\n' | nc -q1 127.0.0.1 9100
```

You should get `hello` back. That is a full round trip through the reactor:
`epoll_wait` wakes on readable, `async_read_some` completes, the handler calls
`async_write` with the same buffer, and the write completes.

To watch the context do something with fewer moving parts:

```sh
goose run libs/asio/example/ticker.goose
```

## 4. Run an HTTP and a WebSocket server

```sh
goose build libs/beast/example/http_server.goose
libs/beast/example/http_server 8080

curl -sv http://127.0.0.1:8080/
```

The response is written into the session buffer it already owns, and the
request was parsed in place — the target `curl` asks for is a span of the bytes
that were read, not a string that was allocated.

```sh
goose run libs/beast/example/ws_echo.goose
```

Point a WebSocket client at `ws://127.0.0.1:8090/ws` and it will echo frames
back.

## 5. Where to go next

- **Understand the design** — why a completion carries an `i64` tag instead of
  a handler, and why there are no strands: [asio design](../explanation/asio-design.md).
- **Look up a function** — [asio reference](../reference/asio.md),
  [beast reference](../reference/beast.md), [pool reference](../reference/pool.md).
- **Reproduce the numbers** — [run the benchmarks](../how-to/run-the-benchmarks.md).
- **Change something** — [CONTRIBUTING.md](https://github.com/bsandham/goost/blob/main/CONTRIBUTING.md), and
  [how `libs/` is organised](../reference/layout.md) if you are adding a
  library.
