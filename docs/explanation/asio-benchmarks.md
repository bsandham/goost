# Benchmarks: Goost vs Boost.Asio

## What is measured

Two echo servers with the same design and the same tuning, plus a raw
`epoll` server as the floor under both:

| server | source | threads | notes |
|---|---|---|---|
| `raw/N` | `libs/asio/bench/raw_echo.cpp` | 1 or 4 | hand-written epoll, one-shot re-arm, accepts in a loop |
| `goost/N` | `libs/asio/example/echo_server.goose` | 1 or 4 | Goost, session table, `SO_REUSEPORT` when N > 1 |
| `asio/N` | `libs/asio/bench/asio_echo.cpp` | 1 or 4 | Boost.Asio 1.83, `shared_ptr<Session>`, `SO_REUSEPORT` when N > 1 |

The raw and Asio servers use a 32 KiB session buffer and the Goost server a
4 KiB one, `TCP_NODELAY`, non-blocking sockets,
level-triggered epoll with `EPOLLONESHOT` and one `EPOLL_CTL_MOD` per operation
start. Every session does `read → write → read`. The Asio server is written
the idiomatic way (`enable_shared_from_this`, lambda handlers,
`asio::async_write`); the Goost server is written the Goost way (session slot
table, tag dispatch in one inlined run block).

The load generator (`libs/asio/bench/loadgen.cpp`) is plain C++ sockets and threads with
no Asio in it, so one generator measures all three:

| mode | shape |
|---|---|
| `pingpong` | 32 connections over 4 client threads, 64-byte request/response, 4 s |
| `pingpong1` | 1 connection, sequential 64-byte request/response, 4 s |
| `latency` | 1 connection, 50,000 sequential requests, per-request RTT percentiles |
| `stream` | 1 connection, 64 KiB writes, server echoes, 4 s |
| `churn` | 4 threads × 8 connections per batch, connect/send/recv/close, 4 s |

`libs/asio/bench/run.py` starts a fresh server per configuration, warms up, runs each
mode, reads the server's `utime+stime` from `/proc/<pid>/stat` around each
mode, records `VmHWM`, and repeats three times; the table is the median.

The machine is a WSL2 guest on a 13th-gen i5-13420H (12 logical CPUs).
The virtualized loopback path dominates the absolute latency: a raw epoll
server is a reliable floor, and both libraries sit on it.

**Compare within a table, not across sessions.** The same binaries measured
~53,000 rps and 38 µs p50 in one session and ~81,000 rps and 27.8 µs p50 in
another; the WSL2 host's state moves the absolute numbers by up to 2×. The
ratios between the three servers were the same in both sessions.

Reproduce:

```sh
python3 libs/asio/bench/run.py --reps 3 --seconds 4
python3 libs/asio/bench/idle_rss.py --conns 1000
```

The userspace half of the same work — parsing, framing, the session buffer —
is measured separately, in nanoseconds per call, by
[`libs/beast/bench/micro.py`](https://github.com/bsandham/goost/blob/main/libs/beast/bench/micro.py) ([where the numbers come from](beast.md#micro-benchmark-the-userspace-half-where-end-to-end-cannot-look)):
a change there is invisible in requests per second.

## Results

| server | ping-pong rps | 1-conn rps | p50 µs | p99 µs | stream MiB/s | conns/s | server CPU s (ping-pong) | peak RSS kB |
|---|---|---|---|---|---|---|---|---|
| raw/1 | 80,926 | 33,708 | 27.7 | 61.5 | 2,795 | 15,691 | 4.0 | 4,848 |
| raw/4 | 93,223 | 33,287 | 27.7 | 63.5 | 2,820 | 57,131 | 6.5 | 9,156 |
| goost/1 | 81,397 | 33,159 | 27.8 | 86.5 | 2,825 | 15,569 | 4.0 | 2,800 |
| goost/4 | 93,954 | 32,157 | 27.8 | 62.2 | 2,793 | 15,320 | 6.5 | 3,484 |
| asio/1 | 75,763 | 33,307 | 27.9 | 61.0 | 2,712 | 15,458 | 4.0 | 3,592 |
| asio/4 | 92,886 | 32,045 | 28.2 | 62.2 | 2,831 | 15,280 | 6.7 | 3,888 |

Reading the table:

* **Throughput is at the syscall floor.** Goost is within noise of a
  hand-written epoll server, which has no library, no session object and no
  dispatch at all: 81.4 k vs 80.9 k rps single-threaded, 94.0 k vs 93.2 k on
  four. Against Asio, Goost is 7 % ahead on the single-threaded ping-pong and
  1 % ahead on four threads.
* **Latency is the same.** p50 is 27.7–28.2 µs for all three servers. The
  p99 figures (61–87 µs) move by 20 µs between runs; no server is reliably
  better.
* **Bulk streaming is at parity.** 2,825 vs 2,712 MiB/s (single-threaded) and
  2,793 vs 2,831 MiB/s (four threads): Goost and Asio trade the lead within
  session noise.
* **CPU time is identical.** 4.0 s for the 4-second ping-pong on one thread;
  6.5 vs 6.7 s on four. The workload is syscall-bound: each round trip costs
  one `epoll_wait`, one `recv`, one `send` and one `EPOLL_CTL_MOD` on the
  server either way, so inline dispatch versus `std::function` + refcount does
  not show up in CPU time.
* **Multi-threading behaves the same.** One context per thread with
  `SO_REUSEPORT`: no shared state, no strands, no work stealing. Both
  libraries scale 1 → 4 threads by ~15 % on ping-pong here, because the single
  client-side generator and the virtualized loopback are the ceiling.
* **Churn is not a usable ranking.** Repeated runs of the same binaries ranged
  from 15 k to 90 k connections/s for all three servers. What limits a run is
  ephemeral-port reuse and SYN retransmit timing on the client side, not the
  accept path; the number moves by 5× between runs of the same binary. The
  medians above are what the harness saw; take the churn column as "all three
  are in the same place", nothing finer.

## Memory per connection

`libs/asio/bench/idle_rss.py` opens 1000 connections, sends nothing, and reads the
server's peak RSS. The raw and Asio servers declare a 32 KiB per-connection
buffer; the Goost rows below were measured with the old 32 KiB build — the
shipped echo server now declares 4 KiB, which measured 4,169 B/connection
(see below).

| server | base RSS | peak RSS with 1000 idle conns | per connection |
|---|---|---|---|
| raw/1 | 3,428 kB | 52,432 kB | 50,180 B |
| goost/1 | 1,792 kB | 33,852 kB | 32,829 B |
| asio/1 | 3,416 kB | 8,004 kB | 4,698 B |
| goost/4 | 1,896 kB | 34,592 kB | 33,480 B |
| asio/4 | 3,636 kB | 8,248 kB | 4,722 B |

This is the one clear loss, and it is a property of the memory model rather
than of the reactor. Goost default-initializes the whole fixed array when a
session is pushed (`buf: u8[32768]` in the measured build), so every one of
the 32 KiB becomes resident at once. Asio's `std::array<char, 32768>` is uninitialized, so only
the pages the reads actually touch become resident — 4.7 KiB for a connection
that has only exchanged 64 bytes.

The buffer, not the bookkeeping, is the difference: rebuilding the same
server with a 4 KiB buffer measured 4,169 B/connection, i.e. ~100 bytes of
slot-table state above the declared buffer. That 4 KiB build is now the
shipped echo server. Under real traffic that fills the
buffer, the two converge; the gap is the *eager* cost, not overhead per
connection. Size buffers to the protocol and it disappears.

Where the eager cost comes from, measured: a struct field `b: u8[32768]` and
`b: u8[..32768] = []` cost the same — 33,536 kB of resident memory for 1,000
empty sessions either way. A limited array keeps its capacity **inline**, so an
empty one is not smaller than a full one; the traffic is the session table's
growth over the struct, not the initialisation of its elements. Goose has no
uninitialised storage to hand out ([Goose reference §5](https://github.com/aardappel/goose/blob/main/docs/reference.md):
"Growth always supplies element values"), so the declared capacity is the only
lever — which is why the 4 KiB server above, not a lazy allocation, is the fix.

Base RSS also shows the fixed costs: the Goost server starts at 1.8 MiB (Goose
runtime + one arena), Asio at 3.4 MiB (libstdc++ + Asio templates), and the
raw server at 3.4 MiB (its per-fd 32 KiB table, zeroed by `resize`).

## Size and build cost

| | Goost | Boost.Asio | raw epoll |
|---|---|---|---|
| library source | 1,222 lines of Goose + 61 lines of C | header-only, thousands of lines | — |
| server source | 140 lines of Goose | 107 lines of C++ | 110 lines of C++ |
| server binary | 107 KB | 196 KB | 27 KB |
| build + link | 1.0 s (`goose build`) | 5.7 s (`g++ -O2`) | 0.2 s |

The Goost binary carries the Goose runtime and the compiled library, so 107 KB
is the whole program; the Asio binary is one `shared_ptr`-and-lambda server
with its template instantiations.

## One optimisation tried, and what it measured

Asio's `epoll_reactor` (and goost by default) registers every descriptor with
`EPOLLONESHOT`, so the kernel drops the interest when it reports an event and
the reactor issues an `EPOLL_CTL_MOD` when the handler starts the next
operation. A hand-written server usually keeps the interest armed instead, and
goost can now do that too:

```goose
asio::init(ctx);
asio::persist_interest(ctx);     // keep the mask armed: no per-op MOD
```

Measured with the same echo server and load generator, five alternating runs
of each: 12.45 µs of server CPU per round trip with one-shot arming, 12.27 µs
with persistent arming (about 1 %, the cost of one `epoll_ctl` on this host),
no errors under 256 KiB streaming or 34 k connections/s of churn. The raw
epoll server is 12.36 µs, so the remaining library overhead is under 1 % and
the benchmark has nothing left to win: the machine, not the library, decides
these four syscalls. Persistent arming stays an option rather than the
default, because a handler that stops reading while data is pending makes the
kernel report the descriptor again, and the reactor then has to drop the
interest itself (the `spare` path in `dispatch_ready`).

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
   Asio does, so each new connection costs one completion and one
   `EPOLL_CTL_MOD` on top of the `accept4`. The raw server loops `accept4`
   until `EAGAIN`; in this environment the difference could not be measured
   (churn is dominated by client-side effects), but it is a structural extra
   cost per connection that a batch-accept API would remove.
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
