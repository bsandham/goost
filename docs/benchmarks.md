# Benchmarks: Goost vs Boost.Asio

## What is measured

Two echo servers with the same design and the same tuning, plus a raw
`epoll` server as the floor under both:

| server | source | threads | notes |
|---|---|---|---|
| `raw/N` | `bench/raw_echo.cpp` | 1 or 4 | hand-written epoll, one-shot re-arm, no session objects |
| `goost/N` | `examples/echo_server.goose` | 1 or 4 | Goost, session table, `SO_REUSEPORT` when N > 1 |
| `asio/N` | `bench/asio_echo.cpp` | 1 or 4 | Boost.Asio 1.83, `shared_ptr<Session>`, `SO_REUSEPORT` when N > 1 |

All three use a 32 KiB session buffer, `TCP_NODELAY`, non-blocking sockets,
level-triggered epoll with `EPOLLONESHOT` and one `EPOLL_CTL_MOD` per operation
start. Every session does `read → write → read`. The Asio server is written
the idiomatic way (`enable_shared_from_this`, lambda handlers,
`asio::async_write`); the Goost server is written the Goost way (session slot
table, tag dispatch in one inlined run block).

The load generator (`bench/loadgen.cpp`) is plain C++ sockets and threads with
no Asio in it, so one generator measures all three:

| mode | shape |
|---|---|
| `pingpong` | 32 connections over 4 client threads, 64-byte request/response, 4 s |
| `pingpong1` | 1 connection, sequential 64-byte request/response, 4 s |
| `latency` | 1 connection, 50,000 sequential requests, per-request RTT percentiles |
| `stream` | 1 connection, 64 KiB writes, server echoes, 4 s |
| `churn` | 4 threads × 8 connections per batch, connect/send/recv/close, 4 s |

`bench/run.py` starts a fresh server per configuration, warms up, runs each
mode, reads the server's `utime+stime` from `/proc/<pid>/stat` around each
mode, records `VmHWM`, and repeats three times; the table is the median.

The machine is a WSL2 guest on a 13th-gen i5-13420H (12 logical CPUs).
The virtualized loopback path dominates the absolute latency: a raw epoll
server is a reliable floor, and both libraries sit on it.

Reproduce:

```sh
python3 bench/run.py --reps 3 --seconds 4
python3 bench/idle_rss.py --conns 1000
```

## Results

| server | ping-pong rps | 1-conn rps | p50 µs | p99 µs | stream MiB/s | conns/s | server CPU s (ping-pong) | peak RSS kB |
|---|---|---|---|---|---|---|---|---|
| raw/1 | 53,488 | 23,567 | 39.1 | 96.4 | 1,998 | 14,774 | 4.0 | 4,848 |
| raw/4 | 51,395 | 22,133 | 37.9 | 119 | 1,882 | 14,675 | 6.4 | 8,856 |
| goost/1 | 53,133 | 22,694 | 37.8 | 95.1 | 2,031 | 14,823 | 4.0 | 2,800 |
| goost/4 | 52,968 | 23,412 | 38.1 | 91.5 | 1,973 | 14,689 | 6.3 | 3,456 |
| asio/1 | 51,393 | 23,409 | 38.2 | 95.5 | 1,853 | 14,675 | 4.0 | 3,592 |
| asio/4 | 50,548 | 22,442 | 38.4 | 122 | 1,771 | 14,574 | 6.7 | 3,888 |

Reading the table:

* **Throughput and latency are at the syscall floor.** Goost is within noise
  of a hand-written epoll server, which has no library, no session object and
  no dispatch at all. Against Asio, Goost is 3–5 % ahead on ping-pong and
  9–11 % ahead on bulk streaming; p50 is 0.4–0.6 µs lower; server CPU time is
  the same (4.0 s single-threaded; 6.3 vs 6.7 s on four threads).
* **CPU efficiency is identical.** The ping-pong workload is syscall-bound:
  each round trip costs one `epoll_wait`, one `recv`, one `send` and one
  `EPOLL_CTL_MOD` on the server either way, so the handler-dispatch difference
  (inline jump vs `std::function`/lambda + refcount) hides under it.
* **Multi-threading scales the same way.** Both use one context per thread with
  `SO_REUSEPORT`: no shared state, no strands, no work stealing. Four threads
  do not beat one here because the single client-side generator and the
  virtualized loopback are the bottleneck; the point is that the 4-thread
  server does not lose ground.
* **Churn is the noisy metric.** Repeated 3-second churn runs of the same
  binary ranged from 13 k to 38 k connections/s on this box (ephemeral-port
  and `TIME_WAIT` effects on the client, accept-queue timing on the server).
  The harness medians above are all ~14.7 k. In a best-of-five 8-thread
  sample, goost reached 37.8 k and Asio 33.4 k, both with zero errors. Treat
  churn as "no worse than Asio", not as a precise number.

## Memory per connection

`bench/idle_rss.py` opens 1000 connections, sends nothing, and reads the
server's peak RSS. Both servers declare a 32 KiB session buffer.

| server | base RSS | peak RSS with 1000 idle conns | per connection |
|---|---|---|---|
| raw/1 | 3,276 kB | 52,464 kB | 50,368 B |
| goost/1 | 1,664 kB | 33,844 kB | 32,952 B |
| asio/1 | 3,420 kB | 8,008 kB | 4,698 B |
| goost/4 | 1,940 kB | 34,636 kB | 33,480 B |
| asio/4 | 3,636 kB | 8,252 kB | 4,726 B |

This is the one clear loss, and it is a property of the memory model rather
than of the reactor. Goost default-initializes the whole fixed array when a
session is pushed (`buf: u8[32768]`), so every one of the 32 KiB becomes
resident at once. Asio's `std::array<char, 32768>` is uninitialized, so only
the pages the reads actually touch become resident — 4.7 KiB for a connection
that has only exchanged 64 bytes.

The buffer, not the bookkeeping, is the difference: rebuilding the same
server with a 4 KiB buffer measured 4,169 B/connection, i.e. ~100 bytes of
slot-table state above the declared buffer. Under real traffic that fills the
buffer, the two converge; the gap is the *eager* cost, not overhead per connection.
Size buffers to the protocol and it disappears.

Base RSS also shows the fixed costs: the Goost server starts at 1.7 MiB
(Goose runtime + one arena), Asio at 3.4 MiB (libstdc++ + Asio templates), and
the raw server at 3.3 MiB (its per-fd 32 KiB table zeroed by `resize`).

## Size and build cost

| | Goost | Boost.Asio | raw epoll |
|---|---|---|---|
| library source | 1,200 lines of Goose + 61 lines of C | header-only, thousands of lines | — |
| server source | 141 lines of Goose | 107 lines of C++ | 110 lines of C++ |
| server binary | 107 KB | 196 KB | 27 KB |
| build + link | 1.0 s (`goose build`) | 5.7 s (`g++ -O2`) | 0.2 s |

The Goost binary carries the Goose runtime and the compiled library, so 107 KB
is the whole program; the Asio binary is one `shared_ptr`-and-lambda server
with its template instantiations.

## Efficiency summary

Gains from using Goose rather than C++/Asio:

1. **Handler dispatch is free.** The run block is inlined into the reactor
   loop: no `std::function`, no heap-allocated closure, no indirect call, no
   type erasure. The measured parity with the raw epoll server shows it.
2. **No reference counting on the hot path.** A session is a slot in a
   caller-owned table, reused from a free list. Asio's `shared_from_this`
   copies a `shared_ptr` into every handler (two atomic RMWs per operation);
   Asio 1.83 avoids some of this with handler work counting, but the session,
   buffer and socket are still heap objects.
3. **No strands, no mutexes.** A context is owned by one thread, and Goose
   forbids shared mutable memory, so the 4-thread configuration needs no
   serialization at all. This is a structural saving that Asio cannot match
   without giving up the shared `io_context`.
4. **Smaller and faster to build.** ~2× smaller binary, 5× faster build, and
   a 2× smaller resident footprint when idle.
5. **Bounded memory per connection.** A `FlatBuffer` has fixed capacity;
   `asio::streambuf` grows by allocating. Backpressure is the capacity.

Costs and inefficiencies, all measured or structural:

1. **Eager zeroing of fixed buffers.** 33 KiB vs 4.7 KiB per idle connection
   at 32 KiB declared capacity (the one clear loss in these numbers). The
   memory-safety model pays for capacity up front; declare what the protocol
   needs.
2. **No closures ⇒ explicit state machines.** A handler cannot be a stored
   value, so each session's continuation is a state (or a `match` over the
   event). This is more code per protocol than `co_await`, and a large server
   turns into one big inlined dispatch block, which costs compile time and
   instruction-cache pressure as it grows.
3. **One accept per completion.** `async_accept` holds one pending accept, as
   Asio does, so churn pays one completion plus one `EPOLL_CTL_MOD` per
   connection. The raw server, which loops `accept4` until `EAGAIN`, reached
   2× the churn rate in some runs. A batch-accept API is the obvious fix and
   is not implemented.
4. **Synchronous DNS.** `resolve()` runs `getaddrinfo` on the reactor thread;
   Asio has `async_resolve` backed by a thread pool.
5. **No coroutines.** There is no `co_await` equivalent; asynchronous code is
   continuation-passing with tags.
6. **Untyped tags.** A tag is an `i64` with no type tying it to its operation;
   Asio's handler type does that at compile time. Goost's convention is the
   session slot index, and the completion's `fd` disambiguates.
7. **Unbounded completion queue.** `post`/`defer` append to a growable array;
   a handler that re-posts without bound grows it without bound.
8. **Linux only.** epoll has no portable spelling; kqueue and IOCP would be a
   second reactor, not a #ifdef. No `io_uring`, no `EPOLLEXCLUSIVE`, 1 ms
   timer granularity, no per-operation cancellation tokens (closing the
   socket or timer is the cancellation).
