#!/usr/bin/env python3
"""Goost vs Boost.Asio echo-server benchmark.

Starts each server, drives it with the same plain-C++ load generator, and
records throughput, latency, server CPU time and peak RSS. Writes
results.json and prints a markdown table.

    python3 bench/run.py [--reps N] [--seconds S] [--only name,...]

The server binaries are built first (goose build, g++, g++ with Boost
headers). Boost is found via $BOOST_INCLUDE, /home/sandh/boost or /usr/include.
"""
import argparse
import json
import os
import re
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.dirname(HERE)          # libs/<lib>
ROOT = os.path.dirname(os.path.dirname(LIB))   # the package root


def _default_goose():
    """$GOOSE, then `goose` on PATH, then a source build next to home."""
    if os.environ.get("GOOSE"):
        return os.environ["GOOSE"]
    found = shutil.which("goose")
    if found:
        return found
    for cand in ("~/python/goose/build/goose", "~/goose/build/goose"):
        p = os.path.expanduser(cand)
        if os.access(p, os.X_OK):
            return p
    return "goose"


def _default_boost():
    """$BOOST_INCLUDE, then a Boost tree in home, then the system headers."""
    if os.environ.get("BOOST_INCLUDE"):
        return os.environ["BOOST_INCLUDE"]
    for cand in ("~/boost", "/home/sandh/boost"):
        p = os.path.expanduser(cand)
        if os.path.isdir(p):
            return p
    return "/usr/include"


GOOSE = _default_goose()
BOOST = _default_boost()
BUILD = os.path.join(HERE, "build")
CLK_TCK = os.sysconf("SC_CLK_TCK")


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def build():
    os.makedirs(BUILD, exist_ok=True)
    print("building loadgen ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-o", os.path.join(BUILD, "loadgen"),
         os.path.join(HERE, "loadgen.cpp")])
    print("building raw_echo ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-o", os.path.join(BUILD, "raw_echo"),
         os.path.join(HERE, "raw_echo.cpp"), "-pthread"])
    print("building asio_echo ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-I", BOOST, "-o", os.path.join(BUILD, "asio_echo"),
         os.path.join(HERE, "asio_echo.cpp"), "-pthread"])
    print("building goost_echo ...", flush=True)
    src = os.path.join(LIB, "example", "echo_server.goose")
    run([GOOSE, "build", "-o", os.path.join(BUILD, "goost_echo"), src])


def cpu_seconds(pid):
    with open(f"/proc/{pid}/stat") as f:
        fields = f.read().rsplit(")", 1)[1].split()
    # after comm: state is fields[0]; utime is field 14 of the full line
    utime, stime = int(fields[11]), int(fields[12])
    return (utime + stime) / CLK_TCK


def peak_rss_kb(pid):
    try:
        with open(f"/proc/{pid}/status") as f:
            for line in f:
                if line.startswith("VmHWM:"):
                    return int(line.split()[1])
    except FileNotFoundError:
        pass
    return 0


def wait_port(port, timeout=10.0):
    end = time.time() + timeout
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return True
        except OSError:
            time.sleep(0.02)
    return False


def parse_kv(line):
    out = {}
    for tok in line.split():
        if "=" in tok:
            k, v = tok.split("=", 1)
            out[k] = v
    return out


def measure(loadgen, mode, args):
    line = subprocess.run([loadgen, mode] + [str(a) for a in args], check=True,
                          capture_output=True, text=True).stdout.strip()
    return parse_kv(line)


def one_config(name, binary, threads, reps, seconds):
    """Run every load mode against one server, reps times."""
    port = 9300 + one_config.port
    one_config.port += 1
    samples = {}
    cpu_total, rss = 0.0, 0
    for rep in range(reps):
        proc = subprocess.Popen([binary, str(port), str(threads)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            if not wait_port(port):
                raise RuntimeError(f"{name} did not listen on {port}")
            # warmup
            measure(os.path.join(BUILD, "loadgen"), "pingpong",
                    ["127.0.0.1", port, 16, 2, 1])
            for mode, args in (
                ("pingpong", ["127.0.0.1", port, 32, 4, seconds]),
                ("pingpong1", ["127.0.0.1", port, 1, 1, seconds]),
                ("latency", ["127.0.0.1", port, 50000]),
                ("stream", ["127.0.0.1", port, 1, 64, seconds]),
                ("churn", ["127.0.0.1", port, 8, 4, seconds]),
            ):
                c0 = cpu_seconds(proc.pid)
                if mode == "pingpong1":
                    res = measure(os.path.join(BUILD, "loadgen"), "pingpong", args)
                else:
                    res = measure(os.path.join(BUILD, "loadgen"), mode, args)
                c1 = cpu_seconds(proc.pid)
                for k, v in res.items():
                    if k in ("mode", "conns", "threads", "seconds", "iters", "chunk_kb",
                             "conns_per_batch", "errors"):
                        continue
                    samples.setdefault(f"{mode}.{k}", []).append(float(v))
                samples.setdefault(f"{mode}.cpu_s", []).append(c1 - c0)
            rss = max(rss, peak_rss_kb(proc.pid))
        finally:
            proc.send_signal(signal.SIGKILL)
            proc.wait()
    med = {k: statistics.median(v) for k, v in samples.items()}
    med["rss_kb"] = rss
    med["server_threads"] = threads
    return med


def fmt(v, nd=0):
    return f"{v:,.{nd}f}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--seconds", type=float, default=4.0)
    ap.add_argument("--only", default="")
    ap.add_argument("--skip-build", action="store_true")
    args = ap.parse_args()

    if not args.skip_build:
        build()
    loadgen = os.path.join(BUILD, "loadgen")

    configs = [
        ("raw/1", os.path.join(BUILD, "raw_echo"), 1),
        ("raw/4", os.path.join(BUILD, "raw_echo"), 4),
        ("goost/1", os.path.join(BUILD, "goost_echo"), 1),
        ("goost/4", os.path.join(BUILD, "goost_echo"), 4),
        ("asio/1", os.path.join(BUILD, "asio_echo"), 1),
        ("asio/4", os.path.join(BUILD, "asio_echo"), 4),
    ]
    if args.only:
        keep = args.only.split(",")
        configs = [c for c in configs if c[0] in keep or c[0].split("/")[0] in keep]

    one_config.port = 0
    results = {}
    for name, binary, threads in configs:
        print(f"--- {name}", flush=True)
        results[name] = one_config(name, binary, threads, args.reps, args.seconds)
        r = results[name]
        print(f"  pingpong {fmt(r.get('pingpong.rps', 0))} rps  "
              f"single {fmt(r.get('pingpong1.rps', 0))} rps  "
              f"p50 {r.get('latency.p50_us', 0):.1f} us  "
              f"stream {fmt(r.get('stream.mib_s', 0), 1)} MiB/s  "
              f"churn {fmt(r.get('churn.conns_s', 0))}/s  "
              f"rss {r['rss_kb']} kB", flush=True)

    out = os.path.join(HERE, "results.json")
    with open(out, "w") as f:
        json.dump({"configs": results, "reps": args.reps, "seconds": args.seconds,
                   "cpu": os.uname().machine, "kernel": os.uname().release}, f, indent=2)
    print(f"\nwrote {out}")

    # Markdown summary
    cols = [
        ("pingpong.rps", "ping-pong rps"),
        ("pingpong1.rps", "1-conn rps"),
        ("latency.p50_us", "p50 µs"),
        ("latency.p99_us", "p99 µs"),
        ("stream.mib_s", "stream MiB/s"),
        ("churn.conns_s", "conns/s"),
        ("pingpong.cpu_s", "server CPU s (ping-pong)"),
        ("rss_kb", "peak RSS kB"),
    ]
    print("\n| server | " + " | ".join(c[1] for c in cols) + " |")
    print("|---" * (len(cols) + 1) + "|")
    for name, _ in [(n, None) for n in results]:
        r = results[name]
        cells = []
        for key, _ in cols:
            v = r.get(key)
            cells.append("-" if v is None else fmt(v, 1 if v < 100 else 0))
        print(f"| {name} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
