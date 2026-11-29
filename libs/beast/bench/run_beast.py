#!/usr/bin/env python3
"""Goost beast vs Boost.Beast: HTTP/1.1 and WebSocket benchmark.

Starts each server, drives it with the same plain-C++ generator
(bench/httpgen.cpp, no Beast in it), and records throughput, latency, server
CPU per operation and peak RSS. Writes bench/beast_results.json and prints a
markdown table.

    python3 bench/run_beast.py [--reps N] [--seconds S] [--only name,...]

Boost headers are found via $BOOST_INCLUDE, /home/sandh/boost or /usr/include.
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

# One entry per server. `kind` picks the load modes that make sense for it.
SERVERS = {
    "goost-http": dict(kind="http", binary=os.path.join(BUILD, "goost_http"), args=["1", "0"]),
    "beast-http": dict(kind="http", binary=os.path.join(BUILD, "beast_http"), args=["1"]),
    "goost-ws": dict(kind="ws", binary=os.path.join(BUILD, "goost_ws"), args=["1", "0"]),
    "beast-ws": dict(kind="ws", binary=os.path.join(BUILD, "beast_ws"), args=["1"]),
}

# (label, args to httpgen, seconds are the last arg)
MODES = {
    "http": [("http/8c/p1", ["http", 8, 1, 3]),
             ("http/8c/p8", ["http", 8, 8, 3]),
             ("http/32c/p1", ["http", 32, 1, 3]),
             ("http/8c/p32", ["http", 8, 32, 3])],
    "ws": [("ws/8c/64B/p1", ["ws", 8, 64, 1, 3]),
           ("ws/8c/64B/p8", ["ws", 8, 64, 8, 3]),
           ("ws/8c/1KiB/p1", ["ws", 8, 1024, 1, 3]),
           ("ws/32c/64B/p1", ["ws", 32, 64, 1, 3])],
}


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def build():
    os.makedirs(BUILD, exist_ok=True)
    print("building httpgen ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-o", os.path.join(BUILD, "httpgen"),
         os.path.join(HERE, "httpgen.cpp"), "-pthread"])
    print("building beast_http ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-I", BOOST, "-o", os.path.join(BUILD, "beast_http"),
         os.path.join(HERE, "beast_http.cpp"), "-pthread"])
    print("building beast_ws ...", flush=True)
    run(["g++", "-O2", "-std=c++17", "-I", BOOST, "-o", os.path.join(BUILD, "beast_ws"),
         os.path.join(HERE, "beast_ws.cpp"), "-pthread"])
    print("building goost http_server and ws_echo ...", flush=True)
    run([GOOSE, "build", "-o", os.path.join(BUILD, "goost_http"),
         os.path.join(LIB, "example", "http_server.goose")])
    run([GOOSE, "build", "-o", os.path.join(BUILD, "goost_ws"),
         os.path.join(LIB, "example", "ws_echo.goose")])


def cpu_seconds(pid):
    with open(f"/proc/{pid}/stat") as f:
        fields = f.read().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / CLK_TCK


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


def measure(mode, args):
    line = subprocess.run([os.path.join(BUILD, "httpgen"), mode] + [str(a) for a in args],
                          check=True, capture_output=True, text=True).stdout.strip()
    return parse_kv(line)


def one_server(name, spec, reps, port):
    samples = {}
    rss = 0
    for rep in range(reps):
        proc = subprocess.Popen([spec["binary"], str(port)] + spec["args"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            if not wait_port(port):
                raise RuntimeError(f"{name} did not listen on {port}")
            for key, args in MODES[spec["kind"]]:
                c0 = cpu_seconds(proc.pid)
                r = measure(args[0], ["127.0.0.1", port] + args[1:])
                c1 = cpu_seconds(proc.pid)
                trips = float(r.get("trips", r.get("n", 0)))
                samples.setdefault(key, []).append(dict(
                    rps=float(r.get("rps", 0)), trips=trips, secs=c1 - c0, errors=int(r.get("errors", 0))))
            # latency percentiles, once per rep
            mode = "http1" if spec["kind"] == "http" else "ws1"
            r = measure(mode, ["127.0.0.1", port, 20000])
            key = f"{mode}/1c"
            samples.setdefault(key, []).append(dict(
                p50=float(r["p50"]), p99=float(r["p99"]), p999=float(r["p999"]), errors=0))
            rss = max(rss, peak_rss_kb(proc.pid))
        finally:
            proc.send_signal(signal.SIGKILL)
            proc.wait()
            time.sleep(0.2)
    out = {}
    for key, rows in samples.items():
        if "p50" in rows[0]:
            out[key] = dict(p50=statistics.median(r["p50"] for r in rows),
                            p99=statistics.median(r["p99"] for r in rows),
                            p999=statistics.median(r["p999"] for r in rows))
        else:
            rps = statistics.median(r["rps"] for r in rows)
            secs = statistics.median(r["secs"] for r in rows)
            trips = statistics.median(r["trips"] for r in rows)
            out[key] = dict(rps=rps, us_per_op=secs / trips * 1e6 if trips else 0,
                            errors=sum(r["errors"] for r in rows))
    out["_peak_rss_kb"] = rss
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--only", default=None)
    ap.add_argument("--skip-build", action="store_true")
    ap.add_argument("--port", type=int, default=9400)
    a = ap.parse_args()

    if not a.skip_build:
        build()

    names = list(SERVERS)
    if a.only:
        want = a.only.split(",")
        names = [n for n in names if any(w in n for w in want)]

    results = {}
    port = a.port
    for name in names:
        print(f"== {name} (port {port}) ...", flush=True)
        results[name] = one_server(name, SERVERS[name], a.reps, port)
        port += 1
        print(json.dumps(results[name], indent=2), flush=True)

    path = os.path.join(HERE, "beast_results.json")
    with open(path, "w") as f:
        json.dump(results, f, indent=2)
    print(f"wrote {path}")

    # markdown
    print()
    for kind in ("http", "ws"):
        rows = [n for n in results if SERVERS[n]["kind"] == kind]
        if not rows:
            continue
        print(f"### {kind}")
        keys = [k for k in results[rows[0]] if not k.startswith("_") and "1c" not in k]
        hdr = "| server | " + " | ".join(keys) + " | p50 µs | p99 µs | RSS kB |"
        print(hdr)
        print("|" + "---|" * (len(keys) + 4))
        for n in rows:
            r = results[n]
            cells = [f"{r[k]['rps']:,.0f}" for k in keys]
            lat = r.get(f"{kind}1/1c", r.get(f"{kind}1/1c"))
            print(f"| {n} | " + " | ".join(cells) +
                  f" | {lat['p50']:.1f} | {lat['p99']:.1f} | {r['_peak_rss_kb']:,} |")
        print()


if __name__ == "__main__":
    sys.exit(main())
