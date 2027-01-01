// HTTP/1.1 heads: request and response parsing, fields, keep-alive, chunked.
import goost from "../../..";
import goost.beast;

fn check_put_int(v: i64, want: const u8[:]) {
    var buf: u8[32] = [0; 32];
    var o = beast::out(buf[..]);
    beast::put_int(o, v);
    assert(!o.overflow);
    assert(buf[..o.at] == want);
}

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

    // Repeated Connection fields accumulate: close wins in either order,
    // for requests and responses alike (the last field must not erase it).
    let close_first = "GET / HTTP/1.1\r\nConnection: close\r\nConnection: keep-alive\r\n\r\n";
    let rcf, okcf = beast::parse_request_head(close_first);
    assert(okcf == beast::Parse.Ok);
    assert(!rcf.keep_alive);
    let close_last = "GET / HTTP/1.1\r\nConnection: keep-alive\r\nConnection: close\r\n\r\n";
    let rcl, okcl = beast::parse_request_head(close_last);
    assert(okcl == beast::Parse.Ok);
    assert(!rcl.keep_alive);
    let resp_close_first = "HTTP/1.1 200 OK\r\nConnection: close\r\nConnection: keep-alive\r\n\r\n";
    let scf, okscf = beast::parse_response_head(resp_close_first);
    assert(okscf == beast::Parse.Ok);
    assert(!scf.keep_alive);
    let resp_close_last = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nConnection: close\r\n\r\n";
    let scl, okscl = beast::parse_response_head(resp_close_last);
    assert(okscl == beast::Parse.Ok);
    assert(!scl.keep_alive);
    // Accumulation must not invent a close either: repeated keep-alive on
    // HTTP/1.0 still opts in.
    let keep_twice = "GET / HTTP/1.0\r\nConnection: keep-alive\r\nConnection: keep-alive\r\n\r\n";
    let rkt, okkt = beast::parse_request_head(keep_twice);
    assert(okkt == beast::Parse.Ok);
    assert(rkt.keep_alive);

    // Only HTTP/1.0 and HTTP/1.1 are accepted, in both parsers: a later
    // minor (1.9) or another major (2.0) is Bad, not silently 1.x-like.
    let _, bad19 = beast::parse_request_head("GET / HTTP/1.9\r\n\r\n");
    assert(bad19 == beast::Parse.Bad);
    let _, bad20 = beast::parse_request_head("GET / HTTP/2.0\r\n\r\n");
    assert(bad20 == beast::Parse.Bad);
    let _, sbad19 = beast::parse_response_head("HTTP/1.9 200 OK\r\n\r\n");
    assert(sbad19 == beast::Parse.Bad);
    let _, sbad20 = beast::parse_response_head("HTTP/2.0 200 OK\r\n\r\n");
    assert(sbad20 == beast::Parse.Bad);

    // The status code is exactly three digits: no reason phrase is fine,
    // but a fourth digit or a junk byte after the code is Bad.
    let bare, bareok = beast::parse_response_head("HTTP/1.1 200\r\n\r\n");
    assert(bareok == beast::Parse.Ok);
    assert(bare.status == 200);
    let reason, reasonok = beast::parse_response_head("HTTP/1.1 200 OK\r\n\r\n");
    assert(reasonok == beast::Parse.Ok);
    assert(reason.status == 200);
    let _, fourdigit = beast::parse_response_head("HTTP/1.1 2000\r\n\r\n");
    assert(fourdigit == beast::Parse.Bad);
    let _, junkcode = beast::parse_response_head("HTTP/1.1 200X\r\n\r\n");
    assert(junkcode == beast::Parse.Bad);

    // Start lines are validated too: the method is a token, the target
    // holds no controls or HTAB, and the reason phrase no controls.
    let _, badmethod = beast::parse_request_head("G@T / HTTP/1.1\r\n\r\n");
    assert(badmethod == beast::Parse.Bad);
    let _, badtarget = beast::parse_request_head("GET /\x01x HTTP/1.1\r\n\r\n");
    assert(badtarget == beast::Parse.Bad);
    let _, tabtarget = beast::parse_request_head("GET /\tx HTTP/1.1\r\n\r\n");
    assert(tabtarget == beast::Parse.Bad);
    let _, badreason = beast::parse_response_head("HTTP/1.1 200 O\x01K\r\n\r\n");
    assert(badreason == beast::Parse.Bad);
    // An unknown but well-formed method is still Method.Other, and
    // obs-text is allowed in the target and the reason phrase.
    let brew, brewok = beast::parse_request_head("BREW /caf\xe9 HTTP/1.1\r\n\r\n");
    assert(brewok == beast::Parse.Ok);
    assert(brew.method == beast::Method.Other);
    let _, obsreason = beast::parse_response_head("HTTP/1.1 200 caf\xe9\r\n\r\n");
    assert(obsreason == beast::Parse.Ok);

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

    // Chunk extensions are ignored, on data and terminating chunks alike;
    // a bare ';' with nothing after it is still a framing error.
    var ch_ext = beast::Chunked { .. };
    var at_ext: i64 = 0;
    let ext = "5;foo=bar\r\nhello\r\n0\r\n\r\n";
    assert(beast::chunked_step(ch_ext, ext, out[..], at_ext) == ext.len);
    assert(ch_ext.done);
    assert(out[..at_ext] == "hello"[..]);
    var ch_ext0 = beast::Chunked { .. };
    var at_ext0: i64 = 0;
    let ext0 = "5\r\nhello\r\n0;done=yes\r\n\r\n";
    assert(beast::chunked_step(ch_ext0, ext0, out[..], at_ext0) == ext0.len);
    assert(ch_ext0.done);
    assert(out[..at_ext0] == "hello"[..]);
    var ch_bare = beast::Chunked { .. };
    var at_bare: i64 = 0;
    assert(beast::chunked_step(ch_bare, "5;\r\nhello\r\n0\r\n\r\n", out[..], at_bare) == -1);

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

    // Truncation is reported, not silent: a 200 response written into an
    // 8-byte destination fills it exactly and sets overflow, while an
    // exact fit (and an empty put at a full buffer) does not.
    assert(!o.overflow);
    var tiny: u8[8] = [0; 8];
    var to = beast::out(tiny[..]);
    beast::put_status(to, 200);
    beast::put_field_int(to, "Content-Length", 2);
    beast::put(to, "\r\n");
    beast::put(to, "ok");
    assert(to.at == 8);
    assert(to.overflow);
    var exact: u8[2] = [0; 2];
    var eo = beast::out(exact[..]);
    beast::put(eo, "ok");
    beast::put(eo, "");
    assert(eo.at == 2 && !eo.overflow);
    beast::put(eo, "!");
    assert(eo.at == 2 && eo.overflow);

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

    // Chunked writing: sizes are hex, so 16 bytes is "10" and 255 is
    // "ff" (decimal would decode as 22 and fail on "255" as hex 597).
    // An empty chunk is skipped, not written as the terminating "0".
    // The whole wire form must decode back through chunked_step.
    var wire: u8[>..] = [];
    beast::write_response_chunk(wire, "hello");
    beast::write_response_chunk(wire, "0123456789abcdef");
    beast::write_response_chunk(wire, "");
    var big: u8[255] = [0; 255];
    for i in 255 { big[i] = 'x'; }
    beast::write_response_chunk(wire, big[..]);
    beast::write_last_chunk(wire);
    assert(wire[..36] == "5\r\nhello\r\n10\r\n0123456789abcdef\r\nff\r\n"[..]);
    var ch5 = beast::Chunked { .. };
    var decoded: u8[512] = [0; 512];
    var at5: i64 = 0;
    let used5 = beast::chunked_step(ch5, wire[..], decoded[..], at5);
    assert(ch5.done);
    assert(used5 == wire.len);
    assert(at5 == 5 + 16 + 255);
    assert(decoded[..21] == "hello0123456789abcdef"[..]);
    var tail_ok = true;
    var ti: i64 = 21;
    while ti < at5 {
        if decoded[ti] != 'x' { tail_ok = false; }
        ti += 1;
    }
    assert(tail_ok);

    // put_int at the edges, including i64 min, whose magnitude cannot
    // be formed by negation.
    check_put_int(0, "0");
    check_put_int(-42, "-42");
    check_put_int(1234567890123, "1234567890123");
    check_put_int(-9223372036854775807 - 1, "-9223372036854775808");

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

    // BadFraming: ambiguous or unsupported body framing is rejected with
    // the reason in framing_error, for request and response heads alike.
    // Content-Length together with Transfer-Encoding, in either order.
    let bf1, bf1r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf1r == beast::Parse.BadFraming);
    assert(bf1.framing_error == beast::FramingError.LengthAndTransferEncoding);
    let bf2, bf2r = beast::parse_request_head("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n");
    assert(bf2r == beast::Parse.BadFraming);
    assert(bf2.framing_error == beast::FramingError.LengthAndTransferEncoding);
    let bf3, bf3r = beast::parse_response_head("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf3r == beast::Parse.BadFraming);
    assert(bf3.framing_error == beast::FramingError.LengthAndTransferEncoding);

    // Duplicate Content-Length, identical or conflicting, is rejected;
    // a comma-joined value is not a number, so it is InvalidLength.
    let bf4, bf4r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\n");
    assert(bf4r == beast::Parse.BadFraming);
    assert(bf4.framing_error == beast::FramingError.DuplicateLength);
    let bf5, bf5r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\n");
    assert(bf5r == beast::Parse.BadFraming);
    assert(bf5.framing_error == beast::FramingError.DuplicateLength);
    let bf6, bf6r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 5, 5\r\n\r\n");
    assert(bf6r == beast::Parse.BadFraming);
    assert(bf6.framing_error == beast::FramingError.InvalidLength);
    let bf7, bf7r = beast::parse_response_head("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\n");
    assert(bf7r == beast::Parse.BadFraming);
    assert(bf7.framing_error == beast::FramingError.DuplicateLength);

    // Invalid Content-Length: empty, trailing junk, and over the
    // 0x7fffffffffffff cap parse_i64 enforces.
    let bf8, bf8r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length:\r\n\r\n");
    assert(bf8r == beast::Parse.BadFraming);
    assert(bf8.framing_error == beast::FramingError.InvalidLength);
    let bf9, bf9r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 12x\r\n\r\n");
    assert(bf9r == beast::Parse.BadFraming);
    assert(bf9.framing_error == beast::FramingError.InvalidLength);
    let bf10, bf10r = beast::parse_request_head("POST / HTTP/1.1\r\nContent-Length: 99999999999999999\r\n\r\n");
    assert(bf10r == beast::Parse.BadFraming);
    assert(bf10.framing_error == beast::FramingError.InvalidLength);
    let bf11, bf11r = beast::parse_response_head("HTTP/1.1 200 OK\r\nContent-Length: 12x\r\n\r\n");
    assert(bf11r == beast::Parse.BadFraming);
    assert(bf11.framing_error == beast::FramingError.InvalidLength);

    // Only a single, unparameterized chunked coding is supported:
    // other codings, a coding list, a duplicate field, and chunked
    // on HTTP/1.0 are all rejected.
    let bf12, bf12r = beast::parse_request_head("POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n");
    assert(bf12r == beast::Parse.BadFraming);
    assert(bf12.framing_error == beast::FramingError.UnsupportedTransferEncoding);
    let bf13, bf13r = beast::parse_request_head("POST / HTTP/1.1\r\nTransfer-Encoding: chunked, gzip\r\n\r\n");
    assert(bf13r == beast::Parse.BadFraming);
    assert(bf13.framing_error == beast::FramingError.UnsupportedTransferEncoding);
    let bf14, bf14r = beast::parse_request_head("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf14r == beast::Parse.BadFraming);
    assert(bf14.framing_error == beast::FramingError.DuplicateTransferEncoding);
    let bf15, bf15r = beast::parse_request_head("POST / HTTP/1.0\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf15r == beast::Parse.BadFraming);
    assert(bf15.framing_error == beast::FramingError.UnsupportedTransferEncoding);
    let bf16, bf16r = beast::parse_response_head("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n");
    assert(bf16r == beast::Parse.BadFraming);
    assert(bf16.framing_error == beast::FramingError.UnsupportedTransferEncoding);
    let bf17, bf17r = beast::parse_response_head("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf17r == beast::Parse.BadFraming);
    assert(bf17.framing_error == beast::FramingError.DuplicateTransferEncoding);
    let bf18, bf18r = beast::parse_response_head("HTTP/1.0 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n");
    assert(bf18r == beast::Parse.BadFraming);
    assert(bf18.framing_error == beast::FramingError.UnsupportedTransferEncoding);

    // The reason text a server can log or send back for each error.
    assert(beast::framing_error_text(beast::FramingError.None) == ""[..]);
    assert(beast::framing_error_text(bf1.framing_error) == "both Content-Length and Transfer-Encoding"[..]);
    assert(beast::framing_error_text(bf4.framing_error) == "duplicate Content-Length"[..]);
    assert(beast::framing_error_text(bf9.framing_error) == "invalid Content-Length"[..]);
    assert(beast::framing_error_text(bf12.framing_error) == "unsupported Transfer-Encoding"[..]);
    assert(beast::framing_error_text(bf14.framing_error) == "duplicate Transfer-Encoding"[..]);

    print("http ok");
}
