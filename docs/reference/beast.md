# `goost.beast` reference

Every public type and function of the `beast` module: HTTP/1.1 heads and
parsing, chunked decoding, the response and request writers, the WebSocket
handshake and the frame codec. Written and kept by hand from
[`libs/beast/`](https://github.com/bsandham/goost/tree/main/libs/beast/) — there is no generated API documentation
for Goose, so if this page disagrees with the source, the source is right and
this page is a bug.

```goose
import goost from "../goost";
import goost.asio;
import goost.beast;
```

`goost.http`, `goost.websocket` and `goost.sha1` import one part each; all three
declare `namespace beast`.

## The one idea: parse in place

A request is not a value that owns strings. It is a set of **offsets into the
buffer you read into**. `beast::target(req, buf)` returns a span of `buf`; no
comparison, no copy, no allocation happens during parsing. That is where the
numbers against Boost.Beast come from — see [beast](../explanation/beast.md) —
and it is also the rule you must respect: **the buffer must outlive the head**,
and the head means nothing against a different buffer than the one it was
parsed from.

## `Parse`

```goose
enum Parse { Ok, NeedMore, Bad }
```

`Ok` — a whole head was parsed. `NeedMore` — what you have so far is a prefix of
a valid head; read more and call again with the same buffer. `Bad` — it can
never become valid; answer 400 and close.

## `Method`

`Get`, `Head`, `Post`, `Put`, `Delete`, `Options`, `Patch`, `Connect`, `Trace`,
`Other`. For `Other`, the text is at `req.method_at` / `req.method_len`, readable
with `method_text(req, buf)`.

## `Request`

| field | meaning |
|---|---|
| `method: Method` | the parsed method |
| `method_at`, `method_len` | text of the method, for `Method.Other` |
| `target_at`, `target_len` | the request target |
| `minor: u8` | `0` for HTTP/1.0, `1` for HTTP/1.1 |
| `nfields`, `fields: FieldSpan[MAX_FIELDS]` | at most **24** fields; more is `Parse.Bad` |
| `head_len` | bytes up to and including the blank line |
| `body_len` | `Content-Length`; `-1` when there is none, `-2` when the body is chunked |
| `keep_alive: bool` | from the version and the `Connection` header |

`FieldSpan` is `{ name_at, name_len, value_at, value_len }` — offsets into the
same buffer.

### Reading a `Request`

| function | what it does |
|---|---|
| `parse_request_head(buf) -> Request, Parse` | parse a head from the front of `buf` |
| `parse_response_head(buf) -> ResponseHead, Parse` | the client side |
| `target(head, buf) -> const u8[:]` | the request target |
| `method_text(head, buf) -> const u8[:]` | the method as text |
| `body(head, buf) -> const u8[:]` | the body that follows `head_len`, as far as `buf` has it |
| `field_name(head, buf, i)` / `field_value(head, buf, i)` | field *i*, by index |
| `resp_field_name` / `resp_field_value` | the same for a response |
| `req_field(head, buf, name) -> const u8[:]` | first field with that name, case-insensitive; empty span when absent |
| `resp_field(head, buf, name) -> const u8[:]` | the same for a response |
| `message_len(head) -> i64` | `head_len + body_len`, or `-1` when the length is not known yet |
| `complete(head, have) -> bool` | whether `have` bytes are a whole message |

A `ResponseHead` has `status: u16`, `minor`, `nfields`, `fields`, `head_len`,
`body_len`, `keep_alive`.

## Chunked bodies

```goose
var ch = beast::Chunked { .. };
var at: i64 = 0;
let used = beast::chunked_step(ch, buf[consumed..], out, at);
consumed += used;
```

| function | what it does |
|---|---|
| `chunked_step(ch, buf, out, out_at&) -> i64` | decode as much as it can. Returns the bytes of `buf` it used, or **-1** for a framing error. `ch.done` is set when the terminating chunk arrived. Decoded bytes are written to `out` at `out_at`, which the call advances. |

The state machine resumes across calls, so a chunk split across two reads is
handled without buffering the whole body. Feed it only the bytes **not yet
consumed**; the returned count is what you compact away.

## Writing responses

Two styles. `Out` is a cursor over a slice you already own and is what a server
uses: nothing allocates, and `put` stops at the end of the slice instead of
overrunning it.

| function | what it does |
|---|---|
| `out(dst: u8[:]) -> Out` | start a writer over `dst` |
| `put(o, s)` / `put_int(o, v)` | append text / a decimal integer |
| `put_status(o, status)` | `HTTP/1.1 <code> <reason>\r\n` |
| `put_field(o, name, value)` / `put_field_int(o, name, value)` | one header line |
| `o.at` | bytes written; the response is `dst[..o.at]` |

`write_*` take a builder (`u8[>..]&`) instead, for a client or a test that
does not mind growth: `write_status`, `write_field`, `write_field_int`,
`end_head`, `write_response(out, status, body, keep_alive)`,
`write_response_chunk(out, chunk)`, `write_last_chunk(out)`,
`write_request(out, method, target, host, body, keep_alive)`.

`status_text(code) -> const u8[:]` is the reason phrase. `connection_text(keep_alive)`
is `"close"` or `"keep-alive"`.

## WebSocket

### Handshake

| function | what it does |
|---|---|
| `accept_key(key, out: u8[>..]&)` | the `Sec-WebSocket-Accept` value for a client key: base64(SHA-1(key + GUID)) |
| `handshake_response(out, key)` | the whole `101 Switching Protocols` response |
| `handshake_request(out, target, host, key)` | the client's opening request |
| `is_handshake(head, buf) -> bool` | whether a parsed request is an upgrade |
| `handshake_key(head, buf) -> const u8[:]` | the client's `Sec-WebSocket-Key`, or empty |

`WS_GUID` is the RFC 6455 constant, exported so a test can compute a key by hand.

### Frames

```goose
struct FrameHead { fin: bool, opcode: u8, masked: bool, mask: u32, len: i64, head_len: i64 }
```

| function | what it does |
|---|---|
| `parse_frame_head(buf) -> FrameHead, Parse` | `Ok` once `head_len` bytes are present. Extended 16- and 64-bit lengths are read; a length that would not fit an `i64` is `Bad`. |
| `frame_len(fh) -> i64` | `head_len + len` |
| `write_frame_head(out, opcode, fin, len, mask, masked)` | append a server or client frame head |
| `put_frame_head(o: Out&, ...)` | the same onto an `Out` |
| `frame_head_len(len, masked) -> i64` | how many bytes the head will take, before writing |
| `unmask(data, mask, at)` | unmask **in place**, with the phase offset `at` for a payload split across reads |
| `mask_byte(m0, m1, m2, m3, phase) -> u8` | one mask byte, for streaming use |
| `next_mask(seed&) -> u32` | a fresh mask from a caller-owned seed |

Opcodes: `OP_CONT`, `OP_TEXT`, `OP_BINARY`, `OP_CLOSE`, `OP_PING`, `OP_PONG`.
Flags: `FIN` (`0x80`), `MASK_BIT` (`0x80`).

`len` is **not** bounded by the session buffer. A payload larger than the
buffer is refused, not fragmented on send.

## SHA-1

```goose
struct Sha1
```

| function | what it does |
|---|---|
| `sha1(data, out: u8[>..]&)` | one-shot digest of `data` |
| `sha1_init(s&)` / `sha1_update(s&, data)` / `sha1_final(s&, out)` | streaming form |

SHA-1 is here because the WebSocket handshake needs it and nothing else does.
It is not a general-purpose hash for this library — it is not constant-time and
is not offered for anything security-sensitive.

## Limits

Three limits are policy, not accidents, and `Parse.Bad` is how they are
enforced: **24 fields per head** (`MAX_FIELDS`), bodies bounded by the session
buffer, and no `permessage-deflate`. Fragmented messages are not reassembled —
a server that echoes frames reassembles at the peer instead. See
[beast](../explanation/beast.md) for what that costs and why it was left out.
