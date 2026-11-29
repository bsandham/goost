// asio — the library module of the goost package.
//
// This is what a program loads to get the whole library:
//
//     import goost from "../goost";
//     import goost.asio;
//
//     var ctx = asio::Context { .. };
//     asio::init(ctx);
//     ...
//     ctx.run() { ev => ... };
//
// or, bare inside the package:
//
//     import asio;
//
// A program that only needs one part may import it directly
// (`import goost.io;`, `import goost.net;`, …); all of them declare
// namespace `asio`, so the call sites are the same either way. This file and
// its siblings in the package root are only the importable front: the code
// is in libs/asio/, the tests in libs/asio/test/, the design and the numbers
// in docs/explanation/.
//
// The differences from Boost.Asio are deliberate and all follow from Goose
// having no heap, no closures and no shared mutable memory:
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

namespace asio;
import .libs.asio.common;
import .libs.asio.io;
import .libs.asio.net;
import .libs.asio.buffer;

let VERSION = "0.1.0";
