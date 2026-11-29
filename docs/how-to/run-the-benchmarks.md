# Run the benchmarks

Five scripts, each comparing Goost against something written in C++ with the
same load generator, on the same machine, in the same run. They need Boost
headers for the C++ side and nothing else.

```sh
export GOOSE=~/python/goose/build/goose   # if goose is not on PATH
export BOOST_INCLUDE=/usr/include         # where the Boost headers are
```

Each script finds `goose` through `$GOOSE`, then `PATH`, then a source build next
to your home directory, and `BOOST_INCLUDE` the same way.

## Echo server, against Boost.Asio

```sh
python3 libs/asio/bench/run.py --reps 3
```

Runs Goost, Boost.Asio and a hand-written raw `epoll` server (the floor: the
same workload with no library in the way) under one ping-pong load generator,
plus a single-connection mode. `--reps` is how many times each configuration
runs; the reported number is the best pass. `--only goost` and `--skip-build`
shorten the loop while you are changing something.

## Memory per idle connection

```sh
python3 libs/asio/bench/idle_rss.py --conns 1000
```

Opens `--conns` idle connections to each server and reads the resident set.
This is the one measurement where Goost loses, and the loss is the eager zeroing
of declared buffers — see [the benchmarks](../explanation/asio-benchmarks.md)
for the accounting.

## HTTP and WebSocket, against Boost.Beast

```sh
python3 libs/beast/bench/run_beast.py --reps 3
```

`--port` moves the servers off 9400 if something is already there.

## The hot paths end-to-end cannot see

```sh
python3 libs/beast/bench/micro.py --processes 9
```

Nanoseconds per call for the parser, the frame codec and the writer, with a
confidence interval. An end-to-end server benchmark cannot resolve a 20 ns
change inside a 28 µs request; this one can. `--ops` and `--cpu` are the knobs
worth touching; pinning the CPU is what makes the interval narrow enough to
conclude anything.

## Batch replacement, against the scalar loop

```sh
python3 libs/pool/bench/batch.py --processes 9 --live 1024 --batch 64
```

## Reading the output

Every script writes its results next to itself (`results.json`,
`beast_results.json`, `idle_rss.json`) and prints a table. Numbers are only
comparable to numbers produced in the same run on the same machine — that is the
whole reason each script measures both sides rather than quoting a figure from
this site. The figures in [Explanation](../explanation/asio-benchmarks.md) are
what one machine produced, with the machine named.
