// HTTP/1.1 messages: Beast's http::request, http::response and its parser,
// in the shape Goose allows.
//
// Beast's parser owns a message, copies field names and values into it, and
// hands you a `request<string_body>`. Here a parsed head is a set of offsets
// into the buffer the caller read into, so parsing copies nothing and a
// request costs no allocation — the caller's read buffer *is* the message.
// Field access is a call with the buffer:
//
//     let req, res = beast::parse_request_head(buf[..used]);
//     if res == beast::Parse.Ok {
//         let target = beast::target(req, buf[..used]);
//         let body = beast::body(req, buf[..used]);
//     }
//
// Serializing is the mirror image: the writers append to a byte buffer, so a
// response head, its body and the next response can share one buffer.
namespace beast;

// How many fields a head may carry. Beast's fields container grows; this is
// the fixed-size analogue, and a head with more fields is rejected (Parse.Bad).
let MAX_FIELDS: i64 = 24;
// Maximum bytes in a start line or field line, excluding its CRLF. Enforced
// before the head is complete, so an unterminated line cannot grow forever.
let MAX_HEADER_LINE: i64 = 8192;

enum Method { Get, Head, Post, Put, Delete, Options, Patch, Connect, Trace, Other }

// Ok: a whole head was parsed. NeedMore: the bytes so far are a prefix of a
// valid head. Bad: invalid syntax. BadFraming: ambiguous or unsupported body
// framing, with the reason in the returned head's framing_error. HeaderTooLarge:
// a line exceeds MAX_HEADER_LINE. Every error is fatal to the connection.
enum Parse { Ok, NeedMore, Bad, BadFraming, HeaderTooLarge }

enum FramingError {
    None, LengthAndTransferEncoding, DuplicateLength, InvalidLength,
    UnsupportedTransferEncoding, DuplicateTransferEncoding,
}

fn framing_error_text(error: FramingError) -> const u8[:] {
    if error == FramingError.LengthAndTransferEncoding { return "both Content-Length and Transfer-Encoding"; }
    if error == FramingError.DuplicateLength { return "duplicate Content-Length"; }
    if error == FramingError.InvalidLength { return "invalid Content-Length"; }
    if error == FramingError.UnsupportedTransferEncoding { return "unsupported Transfer-Encoding"; }
    if error == FramingError.DuplicateTransferEncoding { return "duplicate Transfer-Encoding"; }
    return "";
}

// Where a field's name and value are in the buffer the head came from.
struct FieldSpan { name_at: i64, name_len: i64, value_at: i64, value_len: i64 }

struct Request {
    method: Method,
    method_at: i64,             // method_other text, for Method.Other
    method_len: i64,
    target_at: i64,
    target_len: i64,
    minor: u8,                  // 0 for HTTP/1.0, 1 for HTTP/1.1
    nfields: i64,
    fields: FieldSpan[MAX_FIELDS],
    head_len: i64,              // bytes up to and including the blank line
    body_len: i64,              // Content-Length; -1 none, -2 chunked
    keep_alive: bool,
    framing_error: FramingError = FramingError.None,
}

struct ResponseHead {
    status: u16,
    minor: u8,
    nfields: i64,
    fields: FieldSpan[MAX_FIELDS],
    head_len: i64,
    body_len: i64,
    keep_alive: bool,
    framing_error: FramingError = FramingError.None,
}

// ---- small text helpers --------------------------------------------------

fn http_lower(ch: u8) -> u8 {
    if ch >= 'A' && ch <= 'Z' { return ch + 32; }
    return ch;
}

fn eq(s: const u8[:], t: const u8[:]) -> bool {
    if s.len != t.len { return false; }
    for i in s.len {
        if s[i] != t[i] { return false; }
    }
    return true;
}

fn eq_ci(s: const u8[:], t: const u8[:]) -> bool {
    if s.len != t.len { return false; }
    for i in s.len {
        if http_lower(s[i]) != http_lower(t[i]) { return false; }
    }
    return true;
}

// True when the comma-separated header value `v` contains `tok`, as
// "Connection: keep-alive, Upgrade" does.
fn has_token(v: const u8[:], tok: const u8[:]) -> bool {
    var at: i64 = 0;
    while at < v.len {
        while at < v.len && (v[at] == ' ' || v[at] == '\t' || v[at] == ',') { at += 1; }
        var e = at;
        while e < v.len && v[e] != ',' { e += 1; }
        if eq_ci(trim(v[at..e]), tok) { return true; }
        at = e + 1;
    }
    return false;
}

fn trim(s: const u8[:]) -> const u8[:] {
    var b: i64 = 0;
    var e = s.len;
    while b < e && (s[b] == ' ' || s[b] == '\t') { b += 1; }
    while e > b && (s[e - 1] == ' ' || s[e - 1] == '\t') { e -= 1; }
    return s[b..e];
}

// Index of the CR of the next CRLF at or after `from`, or -1.
fn crlf_at(buf: const u8[:], from: i64) -> i64 {
    var i = from;
    while i + 1 < buf.len {
        if buf[i] == '\r' && buf[i + 1] == '\n' { return i; }
        i += 1;
    }
    return -1;
}

fn find_byte(buf: const u8[:], from: i64, ch: u8) -> i64 { return find_byte_upto(buf, from, buf.len, ch); }

fn find_byte_upto(buf: const u8[:], from: i64, upto: i64, ch: u8) -> i64 {
    var i = from;
    while i < upto {
        if buf[i] == ch { return i; }
        i += 1;
    }
    return -1;
}

fn parse_i64(s: const u8[:]) -> i64, bool {
    if s.len == 0 { return 0, false; }
    var v: i64 = 0;
    for ch in s {
        if ch < '0' || ch > '9' { return 0, false; }
        v = v * 10 + (ch - '0');
        if v > 0x7fffffffffffff { return 0, false; }
    }
    return v, true;
}

// Only heads use this bounded scan; body bytes after the blank line do not
// count. A CR split from its LF is still a valid prefix, including at the limit.
fn head_line_end(buf: const u8[:], from: i64) -> i64, Parse {
    var i = from;
    while i < buf.len && i - from <= MAX_HEADER_LINE {
        if buf[i] == '\r' {
            if i + 1 == buf.len { return -1, Parse.NeedMore; }
            if buf[i + 1] == '\n' { return i, Parse.Ok; }
            return -1, Parse.Bad;
        }
        if buf[i] == '\n' { return -1, Parse.Bad; }
        i += 1;
    }
    if i - from > MAX_HEADER_LINE { return -1, Parse.HeaderTooLarge; }
    return -1, Parse.NeedMore;
}

// RFC 9112 section 5.1: whitespace before ':' must not disguise a framing
// field. Field names and methods are tokens, and values cannot contain
// control bytes except HTAB. obs-fold is rejected rather than unfolded.
fn valid_token(text: const u8[:]) -> bool {
    if text.len == 0 { return false; }
    for ch in text {
        let alpha = (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z');
        let digit = ch >= '0' && ch <= '9';
        if !alpha && !digit && find_byte("!#$%&'*+-.^_`|~", 0, ch) < 0 { return false; }
    }
    return true;
}

fn valid_field(name: const u8[:], value: const u8[:]) -> bool {
    if !valid_token(name) { return false; }
    for ch in value {
        if (ch < 32 && ch != '\t') || ch == 127 { return false; }
    }
    return true;
}

// Shared request/response framing policy. body_len also records which field
// we have seen: -1 neither, -2 Transfer-Encoding, nonnegative Content-Length.
// Strictly reject duplicate lengths, including identical and comma-joined
// values. Only one, unparameterized chunked coding can be decoded here.
fn parse_framing(body_len: i64&, minor: u8, name: const u8[:], value: const u8[:]) -> FramingError {
    if eq_ci(name, "Content-Length") {
        if body_len == -2 { return FramingError.LengthAndTransferEncoding; }
        if body_len >= 0 { return FramingError.DuplicateLength; }
        let length, ok = parse_i64(value);
        if !ok { return FramingError.InvalidLength; }
        body_len = length;
    } else if eq_ci(name, "Transfer-Encoding") {
        if body_len >= 0 { return FramingError.LengthAndTransferEncoding; }
        if body_len == -2 { return FramingError.DuplicateTransferEncoding; }
        if minor == 0 || !eq_ci(value, "chunked") { return FramingError.UnsupportedTransferEncoding; }
        body_len = -2;
    }
    return FramingError.None;
}

// ---- heads ---------------------------------------------------------------

// The index just past the blank line that ends the head, or -1.
fn find_head_end(buf: const u8[:]) -> i64 {
    var i: i64 = 0;
    while i + 3 < buf.len {
        if buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n' {
            return i + 4;
        }
        i += 1;
    }
    return -1;
}

fn parse_method(s: const u8[:]) -> Method {
    if eq(s, "GET") { return Method.Get; }
    if eq(s, "HEAD") { return Method.Head; }
    if eq(s, "POST") { return Method.Post; }
    if eq(s, "PUT") { return Method.Put; }
    if eq(s, "DELETE") { return Method.Delete; }
    if eq(s, "OPTIONS") { return Method.Options; }
    if eq(s, "PATCH") { return Method.Patch; }
    if eq(s, "CONNECT") { return Method.Connect; }
    if eq(s, "TRACE") { return Method.Trace; }
    return Method.Other;
}

fn method_name(m: Method) -> const u8[:] {
    if m == Method.Get { return "GET"; }
    if m == Method.Head { return "HEAD"; }
    if m == Method.Post { return "POST"; }
    if m == Method.Put { return "PUT"; }
    if m == Method.Delete { return "DELETE"; }
    if m == Method.Options { return "OPTIONS"; }
    if m == Method.Patch { return "PATCH"; }
    if m == Method.Connect { return "CONNECT"; }
    if m == Method.Trace { return "TRACE"; }
    return "OTHER";
}

fn status_text(code: u16) -> const u8[:] {
    if code == 101 { return "Switching Protocols"; }
    if code == 200 { return "OK"; }
    if code == 201 { return "Created"; }
    if code == 204 { return "No Content"; }
    if code == 301 { return "Moved Permanently"; }
    if code == 302 { return "Found"; }
    if code == 303 { return "See Other"; }
    if code == 304 { return "Not Modified"; }
    if code == 307 { return "Temporary Redirect"; }
    if code == 308 { return "Permanent Redirect"; }
    if code == 400 { return "Bad Request"; }
    if code == 401 { return "Unauthorized"; }
    if code == 403 { return "Forbidden"; }
    if code == 404 { return "Not Found"; }
    if code == 405 { return "Method Not Allowed"; }
    if code == 409 { return "Conflict"; }
    if code == 411 { return "Length Required"; }
    if code == 413 { return "Payload Too Large"; }
    if code == 414 { return "URI Too Long"; }
    if code == 415 { return "Unsupported Media Type"; }
    if code == 426 { return "Upgrade Required"; }
    if code == 431 { return "Request Header Fields Too Large"; }
    if code == 500 { return "Internal Server Error"; }
    if code == 502 { return "Bad Gateway"; }
    if code == 503 { return "Service Unavailable"; }
    return "Unknown";
}

// Version text ("HTTP/1.1") to a minor version; false unless it is HTTP/1.0
// or HTTP/1.1, the only versions the framing and keep-alive rules cover.
fn parse_version(s: const u8[:]) -> u8, bool {
    guard s.len == 8 else { return 0, false; }
    guard eq(s[..5], "HTTP/") else { return 0, false; }
    guard s[5] == '1' && s[6] == '.' else { return 0, false; }
    guard s[7] == '0' || s[7] == '1' else { return 0, false; }
    return s[7] - '0', true;
}

fn add_field(fields: FieldSpan[:], n: i64&, name_at: i64, name_len: i64,
             value_at: i64, value_len: i64) -> bool {
    if n >= MAX_FIELDS { return false; }
    fields[n] = FieldSpan { name_at: name_at, name_len: name_len, value_at: value_at, value_len: value_len };
    n += 1;
    return true;
}

fn field_name(head: Request, buf: const u8[:], i: i64) -> const u8[:] {
    let f = head.fields[i];
    return buf[f.name_at..f.name_at + f.name_len];
}

fn field_value(head: Request, buf: const u8[:], i: i64) -> const u8[:] {
    let f = head.fields[i];
    return buf[f.value_at..f.value_at + f.value_len];
}

fn resp_field_name(head: ResponseHead, buf: const u8[:], i: i64) -> const u8[:] {
    let f = head.fields[i];
    return buf[f.name_at..f.name_at + f.name_len];
}

fn resp_field_value(head: ResponseHead, buf: const u8[:], i: i64) -> const u8[:] {
    let f = head.fields[i];
    return buf[f.value_at..f.value_at + f.value_len];
}

fn req_field(head: Request, buf: const u8[:], name: const u8[:]) -> const u8[:] {
    for i in head.nfields {
        if eq_ci(field_name(head, buf, i), name) { return field_value(head, buf, i); }
    }
    return "";
}

fn resp_field(head: ResponseHead, buf: const u8[:], name: const u8[:]) -> const u8[:] {
    for i in head.nfields {
        if eq_ci(resp_field_name(head, buf, i), name) { return resp_field_value(head, buf, i); }
    }
    return "";
}

// HTTP/1.1 keeps the connection open unless the peer says close; 1.0 is the
// other way round.
fn keep_alive_from(minor: u8, connection_value: const u8[:]) -> bool {
    if eq_ci(connection_value, "close") { return false; }
    if eq_ci(connection_value, "keep-alive") { return true; }
    return minor >= 1;
}

// A target and body as slices of the parsed buffer.
fn target(head: Request, buf: const u8[:]) -> const u8[:] {
    return buf[head.target_at..head.target_at + head.target_len];
}

fn method_text(head: Request, buf: const u8[:]) -> const u8[:] {
    return buf[head.method_at..head.method_at + head.method_len];
}

// The body the head announced, as a slice of the buffer; empty when the
// message has none, and only valid once `head_len + body_len` bytes are in
// the buffer (see `complete`).
fn body(head: Request, buf: const u8[:]) -> const u8[:] {
    if head.body_len <= 0 { return ""; }
    return buf[head.head_len..head.head_len + head.body_len];
}

// How many bytes the whole message occupies, or -1 when it is chunked (whose
// length is only known from the framing).
fn message_len(head: Request) -> i64 {
    if head.body_len < 0 { return -1; }
    return head.head_len + head.body_len;
}

fn complete(head: Request, have: i64) -> bool {
    let want = message_len(head);
    if want < 0 { return false; }
    return have >= want;
}

// Parse a request head. `res` says whether it is complete; on NeedMore the
// caller reads more bytes and tries again with the longer buffer.
//
// One pass: the head is walked as field lines and the blank line that ends it
// supplies head_len, so the buffer is scanned once per attempt instead of once
// for the end of the head and again per line.
fn parse_request_head(buf: const u8[:]) -> Request, Parse {
    var req = Request { .. };
    // Request line: METHOD SP target SP version.
    let eol, line_result = head_line_end(buf, 0);
    if line_result != Parse.Ok { return Request { .. }, line_result; }
    let sp1 = find_byte(buf[..eol], 0, ' ');
    if sp1 <= 0 { return Request { .. }, Parse.Bad; }
    let sp2 = find_byte(buf[..eol], sp1 + 1, ' ');
    if sp2 <= sp1 + 1 { return Request { .. }, Parse.Bad; }
    // The method is a token (unknown tokens still map to Method.Other) and
    // the target holds no controls, HTAB or DEL; obs-text stays allowed.
    if !valid_token(buf[..sp1]) { return Request { .. }, Parse.Bad; }
    for ch in buf[sp1 + 1..sp2] {
        if ch <= 32 || ch == 127 { return Request { .. }, Parse.Bad; }
    }
    let ver, vok = parse_version(buf[sp2 + 1..eol]);
    if !vok { return Request { .. }, Parse.Bad; }
    req.minor = ver;
    req.method = parse_method(buf[..sp1]);
    req.method_at = 0;
    req.method_len = sp1;
    req.target_at = sp1 + 1;
    req.target_len = sp2 - sp1 - 1;
    req.body_len = -1;
    req.keep_alive = ver >= 1;
    var conn_close = false;
    var conn_keep = false;
    // Fields, until the blank line.
    var at = eol + 2;
    loop {
        let fe, field_result = head_line_end(buf, at);
        if field_result != Parse.Ok { return Request { .. }, field_result; }
        if fe == at { req.head_len = fe + 2; break; }
        let colon = find_byte_upto(buf, at, fe, ':');
        if colon <= at { return Request { .. }, Parse.Bad; }
        let name_at = at;
        let name_len = colon - at;
        if !valid_field(buf[name_at..colon], buf[colon + 1..fe]) { return Request { .. }, Parse.Bad; }
        var value_at = colon + 1;
        while value_at < fe && (buf[value_at] == ' ' || buf[value_at] == '\t') { value_at += 1; }
        var value_end = fe;
        while value_end > value_at && (buf[value_end - 1] == ' ' || buf[value_end - 1] == '\t') { value_end -= 1; }
        if !add_field(req.fields[..], req.nfields, name_at, name_len, value_at, value_end - value_at) {
            return Request { .. }, Parse.Bad;
        }
        let fname = buf[name_at..name_at + name_len];
        let fval = buf[value_at..value_end];
        req.framing_error = parse_framing(req.body_len, ver, fname, fval);
        if req.framing_error != FramingError.None { return req, Parse.BadFraming; }
        if eq_ci(fname, "Connection") {
            // Repeated Connection fields accumulate (RFC 9110 7.6.1: the
            // field value is the list union); close dominates below.
            conn_close = conn_close || has_token(fval, "close");
            conn_keep = conn_keep || has_token(fval, "keep-alive");
        }
        at = fe + 2;
    }
    if conn_close { req.keep_alive = false; }
    else if conn_keep { req.keep_alive = true; }
    return req, Parse.Ok;
}

fn parse_response_head(buf: const u8[:]) -> ResponseHead, Parse {
    var res = ResponseHead { .. };
    let eol, line_result = head_line_end(buf, 0);
    if line_result != Parse.Ok { return ResponseHead { .. }, line_result; }
    let sp1 = find_byte(buf[..eol], 0, ' ');
    if sp1 <= 0 { return ResponseHead { .. }, Parse.Bad; }
    let ver, vok = parse_version(buf[..sp1]);
    if !vok { return ResponseHead { .. }, Parse.Bad; }
    res.minor = ver;
    if sp1 + 4 > eol { return ResponseHead { .. }, Parse.Bad; }
    if sp1 + 4 < eol && buf[sp1 + 4] != ' ' { return ResponseHead { .. }, Parse.Bad; }
    let code, cok = parse_i64(buf[sp1 + 1..sp1 + 4]);
    if !cok || code < 100 || code > 599 { return ResponseHead { .. }, Parse.Bad; }
    // Reason phrase after the single SP: HTAB, SP, VCHAR and obs-text only.
    if sp1 + 4 < eol {
        for ch in buf[sp1 + 5..eol] {
            if (ch < 32 && ch != '\t') || ch == 127 {
                return ResponseHead { .. }, Parse.Bad;
            }
        }
    }
    res.status = code as u16;
    res.body_len = -1;
    res.keep_alive = ver >= 1;
    var conn_close = false;
    var conn_keep = false;
    var at = eol + 2;
    loop {
        let fe, field_result = head_line_end(buf, at);
        if field_result != Parse.Ok { return ResponseHead { .. }, field_result; }
        if fe == at { res.head_len = fe + 2; break; }
        let colon = find_byte_upto(buf, at, fe, ':');
        if colon <= at { return ResponseHead { .. }, Parse.Bad; }
        let name_at = at;
        let name_len = colon - at;
        if !valid_field(buf[name_at..colon], buf[colon + 1..fe]) { return ResponseHead { .. }, Parse.Bad; }
        var value_at = colon + 1;
        while value_at < fe && (buf[value_at] == ' ' || buf[value_at] == '\t') { value_at += 1; }
        var value_end = fe;
        while value_end > value_at && (buf[value_end - 1] == ' ' || buf[value_end - 1] == '\t') { value_end -= 1; }
        if !add_field(res.fields[..], res.nfields, name_at, name_len, value_at, value_end - value_at) {
            return ResponseHead { .. }, Parse.Bad;
        }
        let fname = buf[name_at..name_at + name_len];
        let fval = buf[value_at..value_end];
        res.framing_error = parse_framing(res.body_len, ver, fname, fval);
        if res.framing_error != FramingError.None { return res, Parse.BadFraming; }
        if eq_ci(fname, "Connection") {
            // Repeated Connection fields accumulate (RFC 9110 7.6.1: the
            // field value is the list union); close dominates below.
            conn_close = conn_close || has_token(fval, "close");
            conn_keep = conn_keep || has_token(fval, "keep-alive");
        }
        at = fe + 2;
    }
    if conn_close { res.keep_alive = false; }
    else if conn_keep { res.keep_alive = true; }
    return res, Parse.Ok;
}

// ---- chunked framing -----------------------------------------------------

// A resumable chunked-body decoder: feed it whatever has arrived, and it
// appends decoded bytes to `out`. Beast streams chunked bodies the same way;
// the difference is that this keeps its state in the caller's struct rather
// than in a parser object with a handler callback.
struct Chunked {
    state: u8 = 0,              // 0 size line, 1 data, 2 CRLF after data, 3 trailer, 4 done
    remaining: i64 = 0,
    at: i64 = 0,
    done: bool = false,
}

// Feed it only the bytes that have not been consumed yet; it reports how
// many of them it used, so the caller compacts with that number and reads
// more. `ch.done` says the terminating chunk arrived, and -1 is a framing
// error. Decoded bytes go to `out` at `out_at`.
fn chunked_step(ch: Chunked&, buf: const u8[:], out: u8[:], out_at: i64&) -> i64 {
    loop {
        if ch.done { break; }
        if ch.state == 0 {
            let fe = crlf_at(buf, ch.at);
            if fe < 0 { break; }
            let line = buf[ch.at..fe];
            var size: i64 = 0;
            var digits: i64 = 0;
            var ok = true;
            var i: i64 = 0;
            while i < line.len {
                let c = line[i];
                // Chunk extensions (RFC 9112 section 7.1.1) are ignored, but
                // a bare ';' with nothing after it is still a framing error.
                if c == ';' {
                    if i + 1 >= line.len { ok = false; }
                    break;
                }
                var d: i64 = -1;
                if c >= '0' && c <= '9' { d = c - '0'; }
                else if c >= 'a' && c <= 'f' { d = c - 'a' + 10; }
                else if c >= 'A' && c <= 'F' { d = c - 'A' + 10; }
                else { ok = false; break; }
                size = size * 16 + d;
                digits += 1;
                if size > 0x7fffffffffffff { ok = false; break; }
                i += 1;
            }
            if !ok || digits == 0 {
                ch.at = 0;
                return -1;
            }
            ch.at = fe + 2;
            if size == 0 {
                ch.state = 3;
            } else {
                ch.remaining = size;
                ch.state = 1;
            }
        } else if ch.state == 1 {
            let avail = buf.len - ch.at;
            if avail <= 0 { break; }
            let take = if avail < ch.remaining { avail } else { ch.remaining };
            if out_at + take > out.len {
                ch.at = 0;
                return -1;
            }
            var i: i64 = 0;
            while i < take {
                out[out_at] = buf[ch.at + i];
                out_at += 1;
                i += 1;
            }
            ch.at += take;
            ch.remaining -= take;
            if ch.remaining > 0 { break; }
            ch.state = 2;
        } else if ch.state == 2 {
            if buf.len - ch.at < 2 { break; }
            if buf[ch.at] != '\r' || buf[ch.at + 1] != '\n' {
                ch.at = 0;
                return -1;
            }
            ch.at += 2;
            ch.state = 0;
        } else if ch.state == 3 {
            let fe = crlf_at(buf, ch.at);
            if fe < 0 { break; }
            if fe == ch.at {
                ch.at = fe + 2;
                ch.done = true;
            } else {
                ch.at = fe + 2;     // trailer field, ignored
            }
        }
    }
    let used = ch.at;
    ch.at = 0;
    return used;
}

// ---- writing -------------------------------------------------------------

// A bounded writer over a caller-owned region. Beast's serializer fills a
// message and lets the allocator grow it; a session here serializes into the
// fixed array it already has, so the only thing that travels is a length.
struct Out {
    dst: u8[:],
    at: i64 = 0,
    // Set when put dropped bytes because dst filled up. A caller that
    // already wrote a Content-Length for the full message must check this
    // before sending: o.at alone cannot distinguish an exact fit from a
    // truncation.
    overflow: bool = false,
}

fn out(dst: u8[:]) -> Out { return Out { dst: dst, at: 0, overflow: false }; }

fn put(o: Out&, s: const u8[:]) {
    var i: i64 = 0;
    while i < s.len && o.at < o.dst.len {
        o.dst[o.at] = s[i];
        o.at += 1;
        i += 1;
    }
    if i < s.len { o.overflow = true; }
}

fn put_int(o: Out&, v: i64) {
    if v == 0 { put(o, "0"); return; }
    var digits: u8[20] = [0; 20];
    var n: i64 = 0;
    // Work with x negative throughout: negating i64 min would overflow,
    // so the magnitude is never formed. Division truncates toward zero
    // but % is Euclidean (never negative), so the last digit comes from
    // x - (x / 10) * 10, which is in -9..0.
    var x = v;
    var neg = x < 0;
    if !neg { x = -x; }
    while x < 0 {
        digits[n] = ('0' - (x - (x / 10) * 10)) as u8;
        n += 1;
        x /= 10;
    }
    if neg { put(o, "-"); }
    while n > 0 {
        n -= 1;
        put(o, digits[n..n + 1]);
    }
}

fn put_status(o: Out&, status: u16) {
    put(o, "HTTP/1.1 ");
    put_int(o, status);
    put(o, " ");
    put(o, status_text(status));
    put(o, "\r\n");
}

fn put_field(o: Out&, name: const u8[:], value: const u8[:]) {
    put(o, name);
    put(o, ": ");
    put(o, value);
    put(o, "\r\n");
}

fn put_field_int(o: Out&, name: const u8[:], value: i64) {
    put(o, name);
    put(o, ": ");
    put_int(o, value);
    put(o, "\r\n");
}

fn write_status(out: u8[>..]&, status: u16) {
    format(out, "HTTP/1.1 ", status, " ", status_text(status), "\r\n");
}

fn write_field(out: u8[>..]&, name: const u8[:], value: const u8[:]) {
    format(out, name, ": ", value, "\r\n");
}

fn write_field_int(out: u8[>..]&, name: const u8[:], value: i64) {
    format(out, name, ": ", value, "\r\n");
}

fn end_head(out: u8[>..]&) { format(out, "\r\n"); }

fn connection_text(keep_alive: bool) -> const u8[:] {
    if keep_alive { return "keep-alive"; }
    return "close";
}

// The common response: a status, a body length and body, and the connection
// header that says whether the socket stays open.
fn write_response(out: u8[>..]&, status: u16, body: const u8[:], keep_alive: bool) {
    write_status(out, status);
    write_field_int(out, "Content-Length", body.len);
    write_field(out, "Content-Type", "text/plain");
    write_field(out, "Connection", connection_text(keep_alive));
    end_head(out);
    format(out, body);
}

// A chunked response, for a body whose length is not known up front.
// The size line is hexadecimal (RFC 9112), lowercase, most-significant
// nibble first. An empty chunk is skipped silently: its size line would
// be "0", which is the terminating chunk, so writing it would end the
// body early. Callers finish with write_last_chunk.
fn write_response_chunk(out: u8[>..]&, chunk: const u8[:]) {
    if chunk.len == 0 { return; }
    var digits: u8[16] = [0; 16];
    var n: i64 = 0;
    var x = chunk.len;
    while x > 0 {
        let d = x % 16;
        digits[n] = (if d < 10 { '0' + d } else { 'a' + (d - 10) }) as u8;
        n += 1;
        x /= 16;
    }
    while n > 0 {
        n -= 1;
        format(out, digits[n..n + 1]);
    }
    format(out, "\r\n");
    format(out, chunk, "\r\n");
}

fn write_last_chunk(out: u8[>..]&) { format(out, "0\r\n\r\n"); }

fn write_request(out: u8[>..]&, m: Method, target: const u8[:], host: const u8[:],
                 body: const u8[:], keep_alive: bool) {
    format(out, method_name(m), " ", target, " HTTP/1.1\r\n");
    write_field(out, "Host", host);
    write_field_int(out, "Content-Length", body.len);
    write_field(out, "Connection", connection_text(keep_alive));
    end_head(out);
    format(out, body);
}
