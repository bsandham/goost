#!/usr/bin/env python3
"""Scalar free/take against the batch replacement, with an interval.

bench/batch.goose prints one line per timed pass: "<kernel>,warm,<ns>,<check>".
Each process reports its best pass; a kernel's time is the median of the
per-process values, and the figure is that median divided by the operation
count. The interval resamples processes (20 000 draws), so a difference smaller
than it is not resolved — the same estimator the asio/beast micro-benchmark and
the pool round use.

    python3 libs/pool/bench/batch.py --processes 9 --live 1024 --batch 64
    python3 libs/pool/bench/batch.py --live 1024 --batch 1     # one at a time
"""
import argparse
import os
import random
import statistics as st
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DRAWS = 20000


def build(path):
    goose = os.environ.get("GOOSE") or "goose"
    subprocess.run([goose, "build", "-o", path, os.path.join(HERE, "batch.goose")],
                   check=True, capture_output=True, text=True)


def run(binary, live, batch, ops, cpu):
    out = subprocess.run(["taskset", "-c", str(cpu), binary, str(live), str(batch), str(ops)],
                         check=True, capture_output=True, text=True).stdout
    best = {}
    for line in out.splitlines():
        parts = line.strip().split(",")
        if len(parts) == 4 and parts[1] == "warm":
            best[parts[0]] = int(parts[2])
    if len(best) != 2:
        raise RuntimeError(f"expected both kernels, got: {out!r}")
    return best["scalar"], best["batch"]


def median(xs):
    return st.median(xs)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--processes", type=int, default=9)
    ap.add_argument("--live", type=int, default=1024)
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--ops", type=int, default=262144)
    ap.add_argument("--cpu", type=int, default=2)
    ap.add_argument("--bin", default="")
    args = ap.parse_args()

    binary = args.bin
    if not binary:
        binary = os.path.join(HERE, "build", "batch")
        os.makedirs(os.path.dirname(binary), exist_ok=True)
        build(binary)

    scalar, batch = [], []
    for _ in range(args.processes):
        a, b = run(binary, args.live, args.batch, args.ops, args.cpu)
        scalar.append(a)
        batch.append(b)

    rng = random.Random(20261129)
    ratios = []
    for _ in range(DRAWS):
        pick = [rng.randrange(len(scalar)) for _ in scalar]
        ratios.append(median([batch[i] for i in pick]) / median([scalar[i] for i in pick]))
    ratios.sort()

    print(f"\n{args.live} entries, batches of {args.batch}, {args.ops} replacements, "
          f"median of {args.processes} processes\n")
    print("| kernel | ns per replacement | 95% interval |")
    print("|---|---:|---|")
    for name, values in (("scalar free+take", scalar), ("batch replacement", batch)):
        per_op = [v / args.ops for v in values]
        lo, hi = median(per_op), st.pstdev(values) / st.mean(values)
        print(f"| {name} | {lo:.2f} | ±{hi:.0%} across processes |")
    print(f"\nbatch / scalar = {median(batch) / median(scalar):.3f}, "
          f"95% interval [{ratios[int(0.025 * DRAWS)]:.3f}, {ratios[int(0.975 * DRAWS)]:.3f}]")


if __name__ == "__main__":
    main()
