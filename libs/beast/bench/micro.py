#!/usr/bin/env python3
"""Nanoseconds per call for the hot paths the end-to-end servers cannot resolve.

The echo, HTTP and WebSocket servers sit on the syscall floor: a raw epoll
server and goost differ by under 1%, so a change inside the parser, the frame
codec or the writer is invisible there. This runs `micro.goose` directly.

**Estimator** (the same one `bench/boost_memory/optimise/analyse.py` uses, so
numbers from the two rounds are read the same way): a process reports the best
of its timed passes; a mode's time is the median of the per-process values; the
reported figure is that median divided by the operation count. The interval
resamples the *processes* (20 000 draws) and recomputes the same median, so it
covers process-to-process variation, not the choice of workload.

**Comparing two builds** is the point: `--bin a --bin b` runs both, pairs the
processes (same rep index), and reports the ratio with a bootstrap interval on
the paired differences. A change is only real when that interval excludes 1.

    python3 libs/beast/bench/micro.py --processes 9 --ops 20000
    python3 libs/beast/bench/micro.py --bin /tmp/old --bin /tmp/new --processes 9
"""
import argparse
import os
import random
import statistics as st
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
MODES = ("parse", "frame", "put", "compact")
DRAWS = 20000


def build(path):
    goose = os.environ.get("GOOSE") or "goose"
    subprocess.run([goose, "build", "-o", path, os.path.join(HERE, "micro.goose")],
                   check=True, capture_output=True, text=True)


def run(binary, mode, ops, cpu):
    """One process: its best timed pass, in ns total."""
    out = subprocess.run(["taskset", "-c", str(cpu), binary, mode, str(ops)],
                         check=True, capture_output=True, text=True).stdout
    values = []
    for line in out.splitlines():
        parts = line.strip().split(",")
        if len(parts) == 4 and parts[0] == mode and parts[1] == "warm":
            values.append(int(parts[2]))
    if not values:
        raise RuntimeError(f"no timing line from {binary} {mode}: {out!r}")
    return values[-1]


def median_of(values):
    return st.median(values)


def bootstrap_median(values, draws=DRAWS, seed=20261129):
    rng = random.Random(seed)
    means = sorted(median_of([rng.choice(values) for _ in values]) for _ in range(draws))
    return means[int(0.025 * draws)], means[int(0.975 * draws)]


def bootstrap_ratio(a, b, draws=DRAWS, seed=20261129):
    """Paired over process index: median(b)/median(a), resampling processes."""
    rng = random.Random(seed)
    ratios = []
    n = min(len(a), len(b))
    for _ in range(draws):
        pick = [rng.randrange(n) for _ in range(n)]
        la = median_of([a[i] for i in pick])
        lb = median_of([b[i] for i in pick])
        if la:
            ratios.append(lb / la)
    ratios.sort()
    return ratios[int(0.025 * draws)], ratios[int(0.975 * draws)]


def measure(binary, ops, processes, cpu):
    return {mode: [run(binary, mode, ops, cpu) for _ in range(processes)] for mode in MODES}


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--processes", type=int, default=9)
    ap.add_argument("--ops", type=int, default=20000)
    ap.add_argument("--cpu", type=int, default=2)
    ap.add_argument("--bin", action="append", default=[],
                    help="binary to measure; repeat to compare two. Default: build one")
    args = ap.parse_args()

    if args.bin:
        binaries = args.bin
    else:
        built = os.path.join(HERE, "build", "micro")
        os.makedirs(os.path.dirname(built), exist_ok=True)
        build(built)
        binaries = [built]

    if len(binaries) > 2:
        sys.exit("at most two --bin arguments")

    results = {}
    for name in binaries:
        results[name] = measure(name, args.ops, args.processes, args.cpu)

    if len(binaries) == 1:
        name = binaries[0]
        print(f"\n{name}: ns per call, median of {args.processes} processes, best of the timed passes per process\n")
        print("| mode | ns/call | 95% interval (process resample) | spread of process values |")
        print("|---|---:|---|---:|")
        for mode in MODES:
            values = results[name][mode]
            per_call = [v / args.ops for v in values]
            lo, hi = bootstrap_median(values)
            spread = st.pstdev(values) / st.mean(values) if len(values) > 1 else 0.0
            print(f"| {mode} | {median_of(per_call):.2f} | "
                  f"[{lo / args.ops:.2f}, {hi / args.ops:.2f}] | {spread:.1%} |")
        print("\nA difference smaller than the interval, or comparable to the spread, is not resolved.")
        return

    a, b = binaries
    print(f"\n{a} -> {b}: ratio of medians, paired over {args.processes} processes (lower is faster)\n")
    print("| mode | before ns/call | after ns/call | ratio | 95% interval | verdict |")
    print("|---|---:|---:|---:|---|---|")
    for mode in MODES:
        va, vb = results[a][mode], results[b][mode]
        lo, hi = bootstrap_ratio(va, vb)
        ratio = median_of(vb) / median_of(va)
        if lo > 1.0:
            verdict = "slower"
        elif hi < 1.0:
            verdict = "faster"
        else:
            verdict = "not resolved"
        print(f"| {mode} | {median_of(va) / args.ops:.2f} | {median_of(vb) / args.ops:.2f} | "
              f"{ratio:.3f} | [{lo:.3f}, {hi:.3f}] | {verdict} |")


if __name__ == "__main__":
    main()
