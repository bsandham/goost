// Goost: Boost.Asio reimagined for Goose.
//
// The entry module pulls the library together and states what it is:
//
//   * io_context    io.goose   — the epoll reactor, timers, post/defer
//   * TCP sockets   net.goose  — endpoint, socket, acceptor, async I/O
//   * buffers       buffer.goose — a flat read/write buffer
//
// A program uses a context like asio::io_context:
//
//     import goost from "../";
//     import goost.io;
//     import goost.net;
//
//     var ctx = goost::Context { .. };
//     goost::init(ctx);
//     ...
//     ctx.run() { ev => ... };
//
// The differences from Asio are deliberate and all follow from Goose having
// no heap, no closures and no shared mutable memory:
//
//   * a completion carries a tag (i64) instead of a stored handler; the
//     handler is the block passed to run(), inlined, so dispatch costs a
//     tag compare and no indirect call;
//   * a context is owned by one thread, so there are no strands to
//     serialize handlers and no mutexes to protect state; scale out with
//     one context per thread and SO_REUSEPORT. A strand would be pure
//     overhead here: every completion a thread runs is already serialized,
//     and that thread owns the only copy of the session state;
//   * nothing is reference counted: a socket is an fd, and closing it is
//     the caller's single, explicit action (asio's shared-ownership dance
//     for session lifetime becomes an index in a table the caller owns).

namespace goost;
import common;
import io;
import net;
import buffer;

let VERSION = "0.1.0";
