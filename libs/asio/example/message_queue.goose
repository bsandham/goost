// Bounded message passing with Goose's native typed thread queues.
// Build with `goose build`: thread programs need the native C toolchain.
import os;

struct Message { sequence: i64, value: i64 }

let MESSAGES: i64 = 10000;
let CAPACITY: i64 = 64;

thread_fn producer() {
    for i in MESSAGES {
        let message = Message { sequence: i, value: i * 2 };
        // A refusal means the consumer has not made room yet. Retain the
        // same message and retry; ignoring qput's result would drop it.
        while !qput(message) { sleep_ms(1); }
    }
}

fn main() {
    qlimit<Message>(CAPACITY);
    let worker = thread_spawn(producer);
    var received: i64 = 0;
    var checksum: i64 = 0;
    for i in MESSAGES {
        let message = qget<Message>();
        received += 1;
        checksum += message.value;
    }
    if !thread_wait(worker) { abort("producer failed"); }
    print("messages=", received, " capacity=", CAPACITY, " checksum=", checksum);
}
