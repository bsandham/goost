#!/usr/bin/env python3
"""Memory per connection: open N idle connections to each server and read
the server's peak RSS. Both servers use a 32 KiB session buffer, so this
shows the bookkeeping each library adds around it.

    python3 bench/idle_rss.py [--conns 1000]
"""
import argparse
import json
import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = os.path.join(HERE, "build")


def peak_rss_kb(pid):
    with open(f"/proc/{pid}/status") as f:
        for line in f:
            if line.startswith("VmHWM:"):
                return int(line.split()[1])
    return 0


def wait_port(port, timeout=10.0):
    import socket
    end = time.time() + timeout
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return True
        except OSError:
            time.sleep(0.02)
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--conns", type=int, default=1000)
    ap.add_argument("--only", default="")
    args = ap.parse_args()
    configs = [("raw/1", "raw_echo", 1), ("goost/1", "goost_echo", 1),
               ("asio/1", "asio_echo", 1), ("goost/4", "goost_echo", 4),
               ("asio/4", "asio_echo", 4)]
    if args.only:
        keep = args.only.split(",")
        configs = [c for c in configs if c[0] in keep]
    out = {}
    port = 9600
    for name, binary, threads in configs:
        proc = subprocess.Popen([os.path.join(BUILD, binary), str(port), str(threads)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            if not wait_port(port):
                raise RuntimeError(f"{name} did not listen")
            base = peak_rss_kb(proc.pid)
            subprocess.run([os.path.join(BUILD, "loadgen"), "idle", "127.0.0.1",
                            str(port), str(args.conns), "2"], check=True,
                           capture_output=True)
            used = peak_rss_kb(proc.pid)
            out[name] = {"base_kb": base, "conns": args.conns, "peak_kb": used,
                         "per_conn_bytes": (used - base) * 1024 // args.conns}
            print(f"{name:9s} base {base:7d} kB  peak {used:7d} kB  "
                  f"{out[name]['per_conn_bytes']:6d} B/conn", flush=True)
        finally:
            proc.send_signal(signal.SIGKILL)
            proc.wait()
        port += 1
    with open(os.path.join(HERE, "idle_rss.json"), "w") as f:
        json.dump(out, f, indent=2)


if __name__ == "__main__":
    main()
