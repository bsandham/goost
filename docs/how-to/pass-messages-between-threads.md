# Pass messages between threads

Goose already provides native typed message queues. No Goost container is needed:

| builtin | behaviour |
|---|---|
| `qlimit<Message>(64)` | bound the queue to 64 messages; set before starting producers |
| `qput(message) -> bool` | enqueue a copy; false immediately if full |
| `qget<Message>() -> Message` | wait for and remove the oldest message |
| `qget<Message>(ms) -> Message, bool` | wait up to `ms` milliseconds |
| `qpoll<Message>() -> Message, bool` | receive without waiting |

There is one queue per message type, shared by all producers and consumers of
that type. Use distinct struct types for separate channels. A message must be
flat: no references or slices at any depth. Fixed-size arrays inside a message
can carry bytes without borrowing the sender's memory.

Queue limits must be positive. Always check `qput`'s result: a refused message
was not queued. The example retries; an application may instead reject work or
apply its own backpressure policy. Keep the consumer running while a producer
retries a full queue. Joining that producer before draining its queue can deadlock.

See [`message_queue.goose`](https://github.com/bsandham/goost/blob/main/libs/asio/example/message_queue.goose)
for a producer/consumer example:

```sh
goose build libs/asio/example/message_queue.goose
libs/asio/example/message_queue
```

The producer retries a refused enqueue with a short sleep, preserving messages
when the queue fills. The consumer receives all 10,000 messages and joins the
producer before returning. Expected output:

```text
messages=10000 capacity=64 checksum=99990000
```

This example knows the message count. For a long-running consumer blocked in
`qget`, send an explicit shutdown message before joining it; `thread_wait` waits
for termination and does not request it.

Threads need `goose build` and a native C toolchain; `goose run`'s in-process
backend does not support them. Each worker has its own data stacks and globals;
passing a normal ring-buffer object to a worker does not create a shared queue.

## Use with an Asio reactor

Keep each `asio::Context` on its owning thread. Native queues are separate from
`asio::post` and `asio::post_defer`: `qput` does not wake an epoll wait or create
an Asio completion. Poll worker results with `qpoll` from the context thread,
for example in a periodic timer handler, then handle them or post a local tag.
A blocking `qget` in that thread would stop it serving sockets and timers.

## Queue versus ring buffer

These are bounded message queues, not preallocated ring buffers. In the
[Goose runtime checked on 10 December 2026](https://github.com/aardappel/goose/blob/53f6ea2a1f2e1d748a83951efb76026e22046eeb/src/runtime/runtime_threads.h),
`qput` allocates and copies a linked-list node, then uses a mutex to enqueue it.
The capacity bounds queued messages; it does not remove per-message allocation
or make the queue lock-free. The runtime owns and releases those nodes.

A true shared ring buffer would require runtime/native support: Goose has no
shared mutable memory or atomic operations at the language level. Its native
limited arrays are suitable for a local ring, but cannot directly become a
shared-memory producer/consumer ring. The [Goose threading reference](https://github.com/aardappel/goose/blob/master/docs/reference.md#22-threads)
describes the supported message-passing interface.
