// An HTTP/1.0 GET client: resolve a name, connect with a deadline, send the
// request, read until the server closes, and print the status line.
//
//   http_client example.com [path]
//
// This is the asio shape of a client (resolver -> connect -> write -> read
// loop -> print) with Goost's tags instead of lambdas, and a steady_timer
// that cancels the whole exchange on timeout.
import goost from "..";
import goost.io;
import goost.net;

let TAG_TIMEOUT: i64 = 100;

fn main() {
    let args = args();
    let host = if args.len > 1 { args[1] } else { "example.com" };
    let path = if args.len > 2 { args[2] } else { "/" };

    var ctx = goost::Context { .. };
    if goost::init(ctx) != goost::Err.Ok { abort("epoll"); }

    var eps: goost::Endpoint[>..] = [];
    let re = goost::resolve(host, 80, eps);
    if re != goost::Err.Ok { abort(str("resolve ", host, ": ", goost::err_name(re))); }
    print("resolved ", host, " to ", eps[0]);

    var sock = goost::Socket { .. };
    var timer = goost::make_timer(ctx);
    goost::expires_after(timer, 5000);
    goost::async_wait(ctx, timer, TAG_TIMEOUT);

    var request: u8[>..] = [];
    format(request, "GET ", path, " HTTP/1.0\r\nHost: ", host, "\r\nUser-Agent: goost\r\n\r\n");
    if goost::connect_async(ctx, sock, eps[0], goost::TAG_CONNECT) != goost::Err.Ok { abort("connect"); }

    var body: u8[>..] = [];
    var buf: u8[8192] = [0; 8192];
    var done = false;

    ctx.run() { ev =>
        match ev.op {
            Connect => {
                if ev.err != goost::Err.Ok {
                    print("connect: ", goost::err_name(ev.err));
                    done = true;
                    goost::stop(ctx);
                } else {
                    goost::async_write(ctx, sock, request[..], goost::TAG_WRITE);
                }
            },
            Write => {
                if ev.err != goost::Err.Ok {
                    print("write: ", goost::err_name(ev.err));
                    done = true;
                    goost::stop(ctx);
                } else {
                    goost::async_read_some(ctx, sock, buf[..], goost::TAG_READ);
                }
            },
            Read => {
                if ev.n > 0 { body.append(buf[..ev.n]); }
                if ev.err == goost::Err.Eof {
                    done = true;
                    goost::stop(ctx);
                } else if ev.err != goost::Err.Ok {
                    print("read: ", goost::err_name(ev.err));
                    done = true;
                    goost::stop(ctx);
                } else if body.len > 8192 * 64 {
                    done = true;
                    goost::stop(ctx);
                } else {
                    goost::async_read_some(ctx, sock, buf[..], goost::TAG_READ);
                }
            },
            Timer => {
                print("timed out");
                done = true;
                goost::stop(ctx);
            },
            _ => {},
        }
    };
    if !done { print("stopped"); }
    if body.len > 0 {
        var first: u8[>..] = [];
        for line in body[..] {
            first.push(line);
            if line == '\n' { break; }
        }
        print("status: ", first);
        print("got ", body.len, " bytes");
    }
    goost::cancel_timer(ctx, timer);
    goost::close(ctx, sock);
}
