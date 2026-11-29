// The goost package entry.
//
// The package is `goost`; the library it provides is `asio` (namespace
// `asio`, module `goost.asio`). A program declares the package once in its
// root file and imports the module it needs:
//
//     import goost from "../goost";
//     import goost.asio;        // the whole library
//
// or just one part:
//
//     import goost.io;          // the reactor and timers
//     import goost.net;         // sockets and the acceptor
//
// Loading the entry loads the library module, so `import goost from "..."`
// alone is enough; the `import goost.asio;` line is what says which part of
// goost is wanted and keeps the intent visible.
//
// See asio.goose for the library overview, README.md for the repository and
// libs/<lib>/doc/ for the design and the benchmark results.

namespace asio;
import asio;
