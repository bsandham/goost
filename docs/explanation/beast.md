# beast: Boost.Beast's HTTP and WebSocket layer, in Goose

`goost.beast` is the second layer of this library: HTTP/1.1 messages and
parsing, the WebSocket handshake and frame codec, on top of `goost.asio`.
The interface is Beast's, adapted to what Goose can express (no stored
handlers, no heap, no closures), and the benchmark below compares it with
Boost.Beast 1.83 running the same servers.

```goose
import goost from "..";
import goost.asio;
import goost.beast;

let req, res = beast::parse_request_head(buf[..used]);
if res == beast::Parse.Ok {
    let target = beast::target(req, buf[..used]);
    var w: u8[1024] = [0; 1024];
    var o = beast::out(w[..]);
    beast::put_status(o, 200);
    beast::put_field_int(o, "Content-Length", target.len);
    beast::put(o, "\r\n");
    beast::put(o, target);
    asio::async_write(ctx, sock, w[..o.at], tag);
}
```

## What is in it

| module | lines | what it is |
|---|---|---|
| `libs/beast/sha1.goose` | 147 | SHA-1 (FIPS 180-4), needed by the handshake |
| `libs/beast/http.goose` | 597 | request/response heads, fields, keep-alive, chunked decoding, bounded and growable writers |
| `libs/beast/websocket.goose` | 229 | accept key, handshakes, frame heads, masking, frame lengths |
| `beast.goose` (root) | 7 | the module a program imports; imports the three |

`base64` comes from the Goose standard library (`base64::encode`), which is
the one piece Beast gets from Boost and Goose already has.

## The mapping

| Boost.Beast | goost beast |
|---|---|
| `http::request<Body>` / `http::response<Body>` | `http::Request` / `http::ResponseHead`, offsets into the parse buffer |
| `message.fields` (`vector<field>` of owned strings) | `FieldSpan[MAX_FIELDS]` + `field_name/field_value(head, buf, i)`; nothing copied |
| `http::request_parser<Body>`, `parser.put(...)` | `parse_request_head(buf) -> (Request, Parse)`; `Parse.NeedMore` means read more and call again |
| `http::read(socket, buffer, msg)` | the session's loop: read, `parse_request_head`, then `complete(head, have)` |
| `http::write(socket, msg)` | `write_response(out, status, body, keep_alive)` into a growable buffer, or `Out` + `put_*` into a fixed one |
| `http::status`, `http::field` enums | `u16` status codes and `status_text(code)`; field names are byte strings |
| `beast::flat_buffer` | the session's `u8[BUF]` and `in_len` |
| `websocket::stream<NextLayer>` | `parse_frame_head` / `write_frame_head` / `unmask`, sequenced by the session |
| `ws.async_accept()` | `is_handshake(req, buf)`, `handshake_key(req, buf)`, `handshake_response(out, key)` |
| `ws.async_read` / `ws.async_write` | frame head, payload, then `put_frame_head` + `put` into one write buffer |
| `websocket::detail::maskgen` | `next_mask(seed)` (xorshift) and `unmask(data, mask, at)` |

Two design decisions follow from Goose rather than from taste:

**The message is the read buffer.** Beast copies the head into the message as
it parses, because its fields own their strings. Goose cannot allocate, so a
parsed head holds integer offsets and the accessors take the buffer. This is
also why the HTTP server is fast: a request costs no allocation at all.

**The write buffer is the session's.** Beast's serializer appends to a
message's body and lets the allocator grow it. A session here serializes into
a fixed array it already owns, with `beast::Out` tracking the length, so the
only thing that travels between the parser and the socket is an index.

## What is not implemented

* TLS, `permessage-deflate`, HTTP/2 (Beast's SSL, compression and HTTP/2
  layers are separate Beast components).
* `file_body`, `buffer_body`, streaming responses: a body is a slice, so a
  body larger than the session buffer needs either a bigger buffer or
  `write_response_chunk` + `write_last_chunk` driven by the caller.
* Client-side redirects, proxies, cookies, authentication (Beast puts those
  in `http::` helpers built on messages; the message layer here is enough to
  write them, but they are not written).
* Fragmented *message* reassembly: each frame is answered with the opcode and
  FIN bit it arrived with. That reassembles to the same message at the peer,
  and it costs no extra buffer.
* A configurable field limit: `MAX_FIELDS` is 24 and a head with more is a
  431. Beast's container grows.

## Benchmark against Boost.Beast

Same machine as the asio benchmarks (WSL2, i5-13420H, 12 logical CPUs), same
method: one server at a time, the same plain-C++ load generator for both
(`libs/beast/bench/httpgen.cpp`, which has no Beast in it), three repetitions, medians.
The load generator speaks HTTP/1.1 keep-alive by hand and WebSocket by hand
(handshake, masked frames), so neither server gets a friendlier client.

`goost-http` is `libs/beast/example/http_server.goose`, `beast-http` is
`libs/beast/bench/beast_http.cpp` (session in a `shared_ptr`, lambdas,
`http::async_read` into a `request<string_body>`, `http::async_write`).
`goost-ws` is `libs/beast/example/ws_echo.goose`, `beast-ws` is
`libs/beast/bench/beast_ws.cpp` (`websocket::stream<beast::tcp_stream>`). Both servers
echo the request target / the message, both set `TCP_NODELAY`, both run one
thread with one `io_context`-equivalent.

### HTTP/1.1, requests per second

| server | 8 conns, 1 deep | 8 conns, 8 deep | 32 conns, 1 deep | 8 conns, 32 deep |
|---|---|---|---|---|
| goost-http | **80,731** | **84,037** | **76,950** | **84,492** |
| beast-http | 56,504 | 60,031 | 55,977 | 60,358 |
| | +43 % | +40 % | +37 % | +40 % |

| server | p50 | p99 | p99.9 |
|---|---|---|---|
| goost-http | **28.6 µs** | **54.3 µs** | 152.6 µs |
| beast-http | 31.6 µs | 74.3 µs | 131.9 µs |

### WebSocket, frames per second

| server | 8 conns, 64 B, 1 deep | 8 conns, 64 B, 8 deep | 8 conns, 1 KiB, 1 deep | 32 conns, 64 B, 1 deep |
|---|---|---|---|---|
| goost-ws | **82,358** | **589,048** | **76,267** | **77,549** |
| beast-ws | 65,517 | 69,070 | 62,961 | 63,559 |
| | +26 % | +753 % | +21 % | +22 % |

| server | p50 | p99 |
|---|---|---|
| goost-ws | **27.9 µs** | 77.3 µs |
| beast-ws | 29.1 µs | **55.2 µs** |

The p99s disagree in both directions (Goost better on HTTP, Beast better on
WebSocket) and move by ~20 µs between runs, so read the p50s: Goost is ahead
by 2–3 µs there in both protocols.

### Cost

| | goost-http | beast-http | goost-ws | beast-ws |
|---|---|---|---|---|
| server source | 257 lines Goose | 107 lines C++ | 285 lines Goose | 106 lines C++ |
| library source | 973 lines Goose | headers | 973 lines Goose | headers |
| binary | 116 KB | 1,012 KB | 120 KB | 1,870 KB |
| build + link | 0.66 s | 9.07 s | 0.82 s | 16.17 s |
| peak RSS (8 conns) | 1,916 kB | 4,384 kB | 2,112 kB | 5,048 kB |
| server CPU per request | 12.3 µs | 17.6 µs | 12.1 µs | 15.2 µs |
| ... per frame, 8 deep | — | — | 1.7 µs | 14.5 µs |

## Micro-benchmark: the userspace half, where end-to-end cannot look

The servers above are at the syscall floor — a raw epoll server and goost
differ by under 1% — so a change inside the parser, the frame codec or the
writer is invisible in requests per second. `bench/micro.goose` measures those
functions directly, and `bench/micro.py` runs many processes and bootstraps them
with the estimator the pool round uses (a process reports its best timed pass;
the mode's figure is the median of the per-process values; the interval
resamples the processes).

Two builds, nine processes, 20 000 operations each, same machine:

| mode | before ns/call | after ns/call | ratio | 95% interval | verdict |
|---|---:|---:|---:|---|---|
| `parse` — a 124-byte request head, 6 fields | 241.5 | 187.1 | 0.775 | [0.756, 0.784] | **22.5% faster** |
| `frame` — WS frame head + masked 64-byte payload | 32.6 | 11.8 | 0.363 | [0.357, 0.463] | **2.75x faster** |
| `put` — status + 3 fields + body into 1 KiB | 58.4 | 59.0 | 1.009 | [0.990, 1.020] | not resolved |
| `compact` — consume, find, compact, refill | 37.4 | 34.8 | 0.929 | [0.910, 0.965] | **7% faster** |

"Before" is the same source without the three changes below; "after" is this
tree. What produced them:

* **The head is parsed in one pass.** `parse_request_head` used to call
  `find_head_end` over the whole buffer and then walk the field lines again;
  now the walk *is* the search and the blank line supplies `head_len`
  (see `http.goose`).
* **`unmask` runs four bytes per iteration.** It used to compute a variable
  shift per byte; the four mask bytes are unpacked once and the body XORs four
  positions per iteration, with single bytes only for the head and tail that
  reach the mask phase.
* **The copies are slice moves.** `FlatBuffer.compact` and the chunked payload
  copy use `move_from` instead of byte loops. `put` is also written as a move
  now, and that one is *not* faster — the byte loop was already vectorised — so
  it is recorded here as unresolved rather than as a win.

Not measured here: the reactor's per-event work (`on_readable`, `on_writable`,
`dispatch_ready` in `io.goose`). Those hoist the operation out of the per-fd
array into locals with a single write-back, but the only harness that exercises
them is the end-to-end one, which cannot resolve it. That is the next thing this
bench file should grow.

Reproduce:

```sh
python3 libs/beast/bench/micro.py --processes 9 --ops 20000
python3 libs/beast/bench/micro.py --bin /tmp/old --bin /tmp/new --processes 9
```

## Why Goost wins here, and where the win is not fair

The HTTP win is small enough to explain and large enough to matter (+40 %).
Per request the two servers do the same syscalls (one `recv` per batch of
requests, one `send` per response, one `epoll_wait`), so the difference is
entirely userspace work per request:

* Beast allocates per request: a `shared_ptr<response<string_body>>` to keep
  the response alive across the write, a `std::string` for the body, and
  `prepare_payload` to format the length; the head's fields are rebuilt in
  the message's vector each read (its capacity survives, the entries are
  written again). The Goost server parses in place, writes into the session's
  array, and allocates nothing — the request and the response live in the two
  buffers the session already owns.
* Beast's parser is careful and generic (token tables, chunked decoding,
  body limits, `expect_continue`), and it copies the head. The Goost parser
  is a hand-written scanner over the same bytes.
* The measured server CPU per request says the same thing: 12.3 µs vs
  17.6 µs including syscalls, i.e. about 5 µs more userspace work per request
  on the Beast side. The WebSocket figures are 12.1 vs 15.2 µs, and with 8
  frames per batch 1.7 vs 14.5 µs — that last one is mostly the 8 sends.

The WebSocket pipelined number (+753 %) is **not** a fair fight and should be
read as two points: one, Goost batches every reply it has into a single send
(the session's frame loop appends to one buffer and writes once), while
`websocket::stream` writes one message per `async_write`, so with 8 frames in
flight Beast pays 8 sends and Goost pays 1. Two, per single frame the win is
the honest +26 %, from the same "parse in place, no allocation" difference as
HTTP. A Beast program that wanted the batching would have to stop using
`websocket::stream` and serialize frames itself, at which point it is
reimplementing this layer.

Some of the numbers cut the other way: the goost-ws p99 (77 µs) is worse than
Beast's (55 µs) in this run, and the close/ping paths are less exercised. The
absolute figures move by up to 2× between sessions on this host, as
`docs/explanation/asio-benchmarks.md` describes; compare within a table.

## Reproducing

```sh
python3 libs/beast/bench/run_beast.py --reps 3    # builds both sides, writes beast_results.json
python3 libs/beast/bench/run_beast.py --reps 3 --skip-build --only goost-http,beast-http

`httpgen` itself is `libs/beast/bench/httpgen.cpp`; its four modes are listed
at the top of the file.
```

Manual smoke test of either server:

```sh
./libs/beast/example/http_server 8080 &
curl -v http://127.0.0.1:8080/anything      # keep-alive, echoes the target
./libs/beast/example/ws_echo 8090 &                   # then any WebSocket client at /ws
```
