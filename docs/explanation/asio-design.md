# Goost design: asio's semantics in Goose's model

The repository is the `goost` package; its library is the `asio` module
(`import goost.asio;`, namespace `asio`, one file per area under `libs/asio/`:
`common.goose`, `io.goose`, `net.goose`, `buffer.goose`). This note records what each part of
Boost.Asio became, which Goose features did the work, and where the
reimplementation is weaker than the original by construction rather than by
accident.

## 1. The completion model

Asio stores a handler per operation:

```cpp
socket.async_read_some(buffer(buf), [self](error_code ec, size_t n) { ... });
```

The lambda is heap-allocated, type-erased (or templated into the operation
object), reference-counted through `shared_from_this`, and invoked through an
indirect call. It exists because C++ lets a function object be a value, and
because the operation must outlive the initiating call.

Goose's function values are compile-time entities: they cannot be stored,
returned, or put in data (reference §18). So the handler cannot travel with the
operation. Goost splits it in two:

* the **operation** carries a `tag: i64` — asio's "user data", already used in
  its epoll backend — plus the buffer slice and the interest mask;
* the **handler** is the block passed to `run()`:

```goose
ctx.run() { ev =>
    match ev.tag { ... }
};
```

This is a real trade, and it is the only significant API difference:

* **Gain.** Dispatch is a compare and a jump into code the compiler inlined
  into the loop. There is no `std::function`, no allocation, no atomic
  refcount, and no indirect call. A session's captured state is a local or a
  slot in a table, checked by the compiler, not a heap closure.
* **Loss.** Per-operation callbacks as *values* are gone: a program with many
  unrelated operation kinds expresses dispatch explicitly (a `match`, or case
  functions, which compile to a jump table). Continuation-passing style
  becomes state-machine style. Asio's `co_await` has no Goost equivalent,
  because Goose has no coroutines.

Queued-completion ordering is preserved: completions are pushed to a queue and
delivered from the top of the loop, so a handler never runs inside the
operation that completed (asio's "handlers are never invoked from within the
initiating function" rule).

## 2. The reactor

`io.goose` is a single-threaded epoll proactor:

* descriptors are registered once, with `EPOLLONESHOT | EPOLLIN/OUT | EPOLLRDHUP`;
* each operation start arms the descriptor with one `EPOLL_CTL_MOD`, as
  asio's `epoll_reactor` does;
* after `epoll_wait`, the reactor performs the syscall (`recv`, `send`,
  `accept4`, `getsockopt(SO_ERROR)`) and queues a completion;
* `run` blocks until at least one completion can be delivered, `poll` does one
  non-blocking pass, `run_one` delivers exactly one, and work counting plus
  timers decide when the context is idle.

Read and write slots are independent per descriptor, so a read and a write may
be in flight at once, as in asio. Closing a socket through its context
(`asio::close(ctx, sock)`) cancels both directions with `Err.Aborted`; closing
the raw fd does not, because the reactor cannot know.

Timers are a binary min-heap of `(deadline, tag, timer id)`. `cancel` marks the
id and queues `Aborted`, `expires_after` re-arms, and `next_timeout_ms` gives
`epoll_wait` its deadline. There is no timerfd: the timeout parameter is enough
for a millisecond clock, and avoids one descriptor per timer.

## 3. Memory and ownership

Asio's session lifetime is a reference-count problem: the operation holds the
handler, the handler holds the session, the session holds the socket. Goost
has no heap and no reference counting, so a session is a slot:

```goose
struct Session { used: bool, sock: asio::Socket, buf: u8[32768] }
var sessions: Session[>..] = [];
var free: i32[>..<] = [];       // slots reused, like a slab
```

The slot index is the tag. Buffers are fields of the session, so they are
inline in the same block, and the buffer's lifetime is the slot's — the
compiler proves it, so no `shared_from_this` is needed to keep the buffer
alive across the operation. A connection is closed by clearing its slot; the
next connection reuses the memory with no allocation.

This is also why Goost has `FlatBuffer` instead of `asio::streambuf`: a
streambuf allocates as it grows; a FlatBuffer has fixed capacity, so memory
per connection is bounded and known at compile time. Backpressure becomes
"the buffer is full" instead of an unbounded queue.

## 4. Threads, strands, executors

Asio's executor model exists so handlers can be dispatched onto threads and
serialized by strands. Goose forbids shared mutable memory outright: a worker
is a separate program with its own globals and data stacks, and values cross
threads only through typed queues of flat data.

Therefore:

* an `io_context` is owned by one thread and is never shared, so every handler
  it runs is serialized already;
* a **strand is unnecessary** — there is nothing for it to serialize. This is a
  real efficiency: asio's strand costs an atomic or a mutex per dispatch, and
  Goost pays zero;
* a multi-core server is `N` threads, each with its own `io_context`,
  `Acceptor` and `SO_REUSEPORT` listener; the kernel spreads new connections.
  No shared accept queue, no work-stealing, no locks. The examples and the
  multi-thread benchmark do exactly that;
* `asio::thread_pool` has no direct analogue, because a job is a closure and
  closures cannot cross into a Goose worker. The Goose-native equivalent for
  CPU work is `thread_spawn` + `qput`/`qget` of flat job and result structs,
  which the standard library documents.

The [message-passing guide](../how-to/pass-messages-between-threads.md) shows a
bounded producer/consumer queue and its backpressure policy. Native queues use
runtime locking and per-message allocation; the reactor's local completion queue
is separate. Poll worker messages on the context thread, since a native enqueue
does not wake the reactor.

## 5. What is in C, and why

`src/goost_native.c` is 61 lines:

* `errno` is thread-local in libc, so it is read through a call;
* `getaddrinfo` returns a linked list of `struct addrinfo`, and Goose has no
  pointers, so the addresses are flattened to host-order `u32` values;
* `SIGPIPE` must be ignored before the first `send`, or a closed peer kills the
  process instead of returning `EPIPE`.

Sockets, epoll, `send`/`recv`, `accept4`, `getsockopt`, `shutdown` and `close`
are called directly through an `extern "c"` block: they take scalars, packed
structs and references, which is exactly what Goose's FFI passes. `sockaddr_in`
and `epoll_event` are declared as Goose structs whose packed layout matches the
ABI (16 and 12 bytes), a fact the tests exercise.

## 6. Known gaps

* **Linux only.** `epoll` has no portable spelling; kqueue and IOCP would be
  new implementations of `io.goose`'s reactor, not a port of `net.goose`.
* **No async resolver.** `resolve` calls `getaddrinfo` synchronously. Asio's
  `async_resolve` runs it on a thread pool; Goost could spawn a worker and
  wake the context through a pipe or eventfd, which is not implemented.
* **No `async_read_until` / composed operations.** `async_read` (fill the
  buffer) and `async_read_some` are provided; framing is `FlatBuffer::find`.
* **No cancellation by tag.** Asio's `cancel()`/`cancellation_slot` per
  operation is approximated by closing the socket or the timer; per-operation
  cancellation tokens are not implemented.
* **Tag allocation is manual.** A tag is whatever the caller chooses, so two
  sockets with the same tag need the op to distinguish them (it does: `fd`),
  or the program to encode the slot. Asio's type-safe handler identity is
  replaced by a convention.
* **The run block is one function.** Inline-inlined dispatch keeps the hot path
  free, but a large server's dispatch code is one big block in one function,
  which stresses C compile time and the instruction cache more than many small
  handlers would. This is the cost of "no indirect calls".
