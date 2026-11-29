# beast

Boost.Beast's shape on top of [asio](../asio/): HTTP/1.1 messages and parsing,
and the WebSocket handshake and frame codec.

```goose
import goost from "../../..";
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

| file | what it is |
|---|---|
| `libs/beast/http.goose` | request/response heads, fields as spans into the read buffer, keep-alive, resumable chunked decoding, bounded and growable writers |
| `libs/beast/websocket.goose` | accept key, client and server handshakes, frame heads, masking, frame lengths |
| `libs/beast/sha1.goose` | SHA-1, the handshake's only cryptography |

Parsing copies nothing — a request is a set of offsets into the buffer the
session read into — which is where the HTTP numbers against Boost.Beast come
from. The Beast-to-goost mapping, what is not implemented (TLS, HTTP/2,
`permessage-deflate`, message reassembly), the benchmark against Boost.Beast
and the micro-benchmark of the parser, frame codec and writer are in
[`docs/explanation/beast.md`](../../docs/explanation/beast.md). Run it with `bench/micro.py`.

The API — parsing, the field spans, the writers, the WebSocket handshake and
frame codec — is [`docs/reference/beast.md`](../../docs/reference/beast.md).

Run it: `goose build libs/beast/example/http_server.goose`, then
`libs/beast/example/http_server 8080`, or
`goose build libs/beast/example/ws_echo.goose` and point a WebSocket client at
`ws://127.0.0.1:8090/ws`.
