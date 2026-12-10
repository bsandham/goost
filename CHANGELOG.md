# Changelog

Release notes in prose, newest first. This repository has no release tags yet;
the sections below follow the order the work landed in git, so that a reader can
see what exists and what changed between it.

## Unreleased

### Native bounded message passing

A producer/consumer example and guide show how to use Goose's native typed
queues between threads, handle full queues without losing messages, and join
workers after draining their output. The guide distinguishes these queues from
preallocated rings and explains how to poll results from an Asio context.

### `beast`: reject ambiguous HTTP framing

Both head parsers reject combined framing headers, duplicate lengths,
unsupported transfer encodings and malformed fields. Lines are bounded to
8192 bytes, including incomplete input. Callers must handle the new
`Parse.BadFraming` (with a `FramingError` reason) and `Parse.HeaderTooLarge`
results. Both examples log framing errors, return an error and close.

### Documentation, and the means to trust it

The repository now builds a documentation site with ProperDocs (a drop-in
MkDocs fork) and the Material theme, published to
<https://bsandham.github.io/goost/>. Pages are organised by Diátaxis:
a tutorial that takes you from nothing to a running server, how-to pages for
the benchmarks and for adding a library, a hand-written API reference for all
three libraries, and the design notes and measurements as explanation. The
build is strict — a broken internal link or a missing nav entry fails CI.

CI builds the Goose compiler from source and runs two guards on every push:
`test/run.sh` for behaviour, and the new `test/modules.sh`, which builds every
public module front and every example. The second one exists because the tests
import their parts directly and would not notice a front file that no longer
compiles.

The repository gained a licence (BSL-1.0, the same as Boost), a
`CONTRIBUTING.md` that says what "done" means and how AI-assisted pull requests
are handled, and a dev container that builds the Goose compiler on open. The
README was cut to its five-second version: what this is, one command to try it,
the numbers, and what is *not* there.

Internal document links that pointed into a sibling checkout of Goose now point
at the Goose documentation on GitHub, so they resolve for everyone.

### `pool`: batch replacement, and only that

A third library, `goost.pool`. It does not reimplement `slot_pool` and does not
compete with it; what it adds is the one operation a free/take pair cannot
express — replacing the payload of a set of live slots in a single pass, keeping
their identity and touching no freelist. `replace_batch` and `fill_batch`, both
`inline`, with the contract asserted and the alternatives measured.

### Faster hot paths, and what they cost

The parser, the frame codec and the buffer compaction were reworked, and the
benchmarks grew a micro-benchmark (`libs/beast/bench/micro.py`) for the parts an
end-to-end server benchmark cannot resolve: a 20 ns change is invisible inside a
28 µs request. The measurements, with intervals, are in
[the beast explanation](docs/explanation/beast.md).

### A connect to a free port is refused, and the test says so at once

`asio::connect` to a port nobody listens on reports `Refused` on most hosts, but
a host that drops the SYN instead of resetting it reports `TimedOut`, and both
mean the same thing. The test asserted one or the other against a well-known
port, so on a firewalled host it blocked for the whole TCP timeout before
passing — 4m29s of a test suite that otherwise runs in under a second.

It now takes a port the kernel has just handed out, closes the acceptor holding
it, and connects there: that port is certainly free, so the answer is `Refused`
immediately, on every host, and the assertion is exact again. The suite is back
to well under a second.

### Boost's layout

The repository was reorganised the way Boost organises its own: one package, a
`libs/` directory with one subtree per library, and each library owning its
sources, its C, its tests, its examples, its benchmarks and its README. Two
things had to differ, both because of how Goose defines a package: the
importable module is a thin file in the package root rather than an umbrella
header, and the whole package's C is listed in one sidecar, `goost.build`. The
reasoning is in [repository layout](docs/reference/layout.md).

### `beast`: HTTP/1.1 and WebSocket on top of `asio`

`goost.beast`: request and response heads parsed in place (a request is a set of
offsets into the buffer, not a tree of strings), keep-alive, resumable chunked
decoding, bounded and growable writers, the WebSocket handshake, and the frame
codec with masking. Against Boost.Beast on the same workload it is faster on both
HTTP and WebSocket, and the reason is that Beast allocates per request where
this parses in place. SHA-1 is here because the handshake needs it.

### Benchmarks against Boost.Asio and raw epoll

An echo server measured against Boost.Asio and against a hand-written `epoll`
server — the floor, with no library in the way — under one load generator, plus
memory per idle connection. Goost lands within 1 % of the raw floor. The one
clear loss, eager zeroing of declared buffers, is reported with the rest.

### `asio`: async I/O in the shape of Asio

The first library: an `io_context` over `epoll(7)`, timers, sockets, acceptors,
and a fixed-capacity session buffer. Three deliberate differences from Asio, all
following from Goose having no heap, no closures and no shared mutable memory: a
completion carries an `i64` tag instead of a stored handler; a context is owned
by one thread, so there are no strands and no mutexes; and nothing is reference
counted, so closing a socket is one explicit call rather than a
shared-ownership dance.
