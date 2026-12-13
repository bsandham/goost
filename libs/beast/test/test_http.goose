// HTTP/1.1 heads: request and response parsing, fields, keep-alive, chunked.
import goost from "../../..";
import goost.beast;

fn main() {
    // A request head, with the fields Beast would copy into a message.
    let req_text = "GET /path?q=1 HTTP/1.1\r\nHost: example.com\r\nConnection: keep-alive\r\nX:  a b \r\n\r\n";
    let req, r = beast::parse_request_head(req_text);
    assert(r == beast::Parse.Ok);
    assert(beast::method_name(req.method) == "GET"[..]);
    assert(beast::target(req, req_text) == "/path?q=1"[..]);
    assert(req.minor == 1);
    assert(req.nfields == 3);
    assert(beast::req_field(req, req_text, "host") == "example.com"[..]);
    assert(beast::req_field(req, req_text, "x") == "a b"[..]);   // OWS trimmed
    assert(beast::req_field(req, req_text, "missing").len == 0);
    assert(req.keep_alive);
    assert(req.body_len == -1);
    assert(req.head_len == req_text.len);

    // NeedMore until the blank line arrives, then Ok.
    let partial = "GET / HTTP/1.1\r\nHost: x\r\n";
    let p, pr = beast::parse_request_head(partial);
    assert(pr == beast::Parse.NeedMore);
    let _, bad = beast::parse_request_head("NOT A REQUEST\r\n\r\n");
    assert(bad == beast::Parse.Bad);

    // HTTP/1.0 and Connection: close.
    let old = "GET / HTTP/1.0\r\n\r\n";
    let r10, ok10 = beast::parse_request_head(old);
    assert(ok10 == beast::Parse.Ok);
    assert(!r10.keep_alive);
    let close = "GET / HTTP/1.1\r\nConnection: close\r\n\r\n";
    let rc, okc = beast::parse_request_head(close);
    assert(okc == beast::Parse.Ok);
    assert(!rc.keep_alive);

    // Content-Length and body.
    let post = "POST /p HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello";
    let preq, pok = beast::parse_request_head(post);
    assert(pok == beast::Parse.Ok);
    assert(preq.body_len == 5);
    assert(beast::message_len(preq) == post.len);
    assert(beast::complete(preq, post.len));
    assert(!beast::complete(preq, post.len - 1));
    assert(beast::body(preq, post) == "hello"[..]);
    assert(preq.method == beast::Method.Post);

    // Chunked request: parsed head says -2, then the decoder unfolds it.
    let chunked = "POST /c HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n";
    let creq, cok = beast::parse_request_head(chunked);
    assert(cok == beast::Parse.Ok);
    assert(creq.body_len == -2);
    var ch = beast::Chunked { .. };
    var out: u8[64] = [0; 64];
    var at: i64 = 0;
    let used = beast::chunked_step(ch, chunked[creq.head_len..], out[..], at);
    assert(ch.done);
    assert(used == chunked.len - creq.head_len);
    assert(out[..at] == "hello world"[..]);

    // The same bytes decoded in two pieces: each call reports what it used,
    // which is what the caller compacts its buffer by.
    var ch2 = beast::Chunked { .. };
    var at2: i64 = 0;
    let mid = creq.head_len + 8;            // partway through the first chunk
    let used2 = beast::chunked_step(ch2, chunked[creq.head_len..mid], out[..], at2);
    assert(!ch2.done);
    assert(used2 == 8);
    let used3 = beast::chunked_step(ch2, chunked[mid..], out[..], at2);
    assert(ch2.done);
    assert(used2 + used3 == chunked.len - creq.head_len);
    assert(out[..at2] == "hello world"[..]);

    // A bad size line is a framing error.
    var ch3 = beast::Chunked { .. };
    var at3: i64 = 0;
    assert(beast::chunked_step(ch3, "zz\r\n", out[..], at3) == -1);

    // A chunk larger than the destination is refused.
    var ch4 = beast::Chunked { .. };
    var small: u8[4] = [0; 4];
    var at4: i64 = 0;
    assert(beast::chunked_step(ch4, "5\r\nhello\r\n0\r\n\r\n", small[..], at4) == -1);

    // A response head.
    let resp_text = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n";
    let res, rres = beast::parse_response_head(resp_text);
    assert(rres == beast::Parse.Ok);
    assert(res.status == 404);
    assert(res.body_len == 0);
    assert(res.keep_alive);
    assert(beast::resp_field(res, resp_text, "content-length") == "0"[..]);

    // Writing: the bounded writer, and the format-based one.
    var buf: u8[256] = [0; 256];
    var o = beast::out(buf[..]);
    beast::put_status(o, 200);
    beast::put_field_int(o, "Content-Length", 2);
    beast::put_field(o, "Connection", "keep-alive");
    beast::put(o, "\r\n");
    beast::put(o, "ok");
    assert(buf[..o.at] == "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok"[..]);
    let wr, wres = beast::parse_response_head(buf[..o.at]);
    assert(wres == beast::Parse.Ok);
    assert(wr.status == 200);
    assert(wr.body_len == 2);

    // Reason phrases for codes a server plausibly emits: 201 and 301 must
    // serialise with their real text, not "Unknown", and parse back.
    var created_buf: u8[128] = [0; 128];
    var co = beast::out(created_buf[..]);
    beast::put_status(co, 201);
    beast::put_field_int(co, "Content-Length", 0);
    beast::put(co, "\r\n");
    assert(created_buf[..co.at] == "HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n"[..]);
    let created, cres = beast::parse_response_head(created_buf[..co.at]);
    assert(cres == beast::Parse.Ok);
    assert(created.status == 201);

    var moved_buf: u8[128] = [0; 128];
    var mo = beast::out(moved_buf[..]);
    beast::put_status(mo, 301);
    beast::put_field(mo, "Location", "/new");
    beast::put_field_int(mo, "Content-Length", 0);
    beast::put(mo, "\r\n");
    assert(moved_buf[..mo.at] == "HTTP/1.1 301 Moved Permanently\r\nLocation: /new\r\nContent-Length: 0\r\n\r\n"[..]);
    let moved, mres = beast::parse_response_head(moved_buf[..mo.at]);
    assert(mres == beast::Parse.Ok);
    assert(moved.status == 301);
    assert(beast::resp_field(moved, moved_buf[..mo.at], "location") == "/new"[..]);

    var grown: u8[>..] = [];
    beast::write_response(grown, 200, "hello", true);
    assert(grown == "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Type: text/plain\r\nConnection: keep-alive\r\n\r\nhello"[..]);

    var creq_out: u8[>..] = [];
    beast::write_request(creq_out, beast::Method.Get, "/x", "host", "", true);
    assert(creq_out == "GET /x HTTP/1.1\r\nHost: host\r\nContent-Length: 0\r\nConnection: keep-alive\r\n\r\n"[..]);

    // Field limit: MAX_FIELDS (24) fields parse fine; the 25th is Parse.Bad
    // (which http_server answers 400), not HeaderTooLarge/431 — that is only
    // for an over-long start or field line.
    var many_buf: u8[512] = [0; 512];
    var many = beast::out(many_buf[..]);
    beast::put(many, "GET / HTTP/1.1\r\n");
    for i in 24 { beast::put_field(many, "X", "y"); }
    beast::put(many, "\r\n");
    let many_req, many_res = beast::parse_request_head(many_buf[..many.at]);
    assert(many_res == beast::Parse.Ok);
    assert(many_req.nfields == 24);
    var over_buf: u8[512] = [0; 512];
    var over = beast::out(over_buf[..]);
    beast::put(over, "GET / HTTP/1.1\r\n");
    for i in 25 { beast::put_field(over, "X", "y"); }
    beast::put(over, "\r\n");
    let _, over_res = beast::parse_request_head(over_buf[..over.at]);
    assert(over_res == beast::Parse.Bad);

    print("http ok");
}
