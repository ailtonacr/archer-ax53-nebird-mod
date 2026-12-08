#!/usr/bin/env python3
"""Exercise the native wire contract on real loopback sockets, not firmware."""
import os
from pathlib import Path
import socket
import statistics
import subprocess
import tempfile
import time
import threading
import sys

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "openwrt/gateway-failover/gf-health-x86_64"
PEER = "127.0.0.2"
LOCAL = "127.0.0.1"

def clock_ms():
    return time.clock_gettime_ns(time.CLOCK_BOOTTIME) // 1_000_000

def invoke(port, source=LOCAL, prefix=(), binary=BIN):
    start = time.monotonic_ns()
    result = subprocess.run([*prefix, str(binary), "probe", source, PEER, str(port)],
                            capture_output=True, text=True, timeout=2)
    return result.returncode, result.stdout.strip(), (time.monotonic_ns()-start)/1e6

def port_number():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((PEER, 0))
        return sock.getsockname()[1]

with tempfile.TemporaryDirectory() as tmp:
    cache = Path(tmp) / "health"
    port = port_number()
    def publish(value, stamp=None):
        next_file = cache.with_suffix(".next")
        next_file.write_text(f"{value} {clock_ms() if stamp is None else stamp}\n")
        os.replace(next_file, cache)
    publish("HEALTHY")
    server = subprocess.Popen([str(BIN), "serve", PEER, LOCAL, str(port), str(cache)])
    try:
        for _ in range(30):
            if invoke(port)[:2] == (0, "HEALTHY"):
                break
            time.sleep(.01)
        else:
            raise AssertionError("server did not start")
        times = [invoke(port) for _ in range(50)]
        assert all(t[:2] == (0, "HEALTHY") for t in times)
        print(f"UDP healthy x86 process+socket p50={statistics.median(t[2] for t in times):.3f}ms max={max(t[2] for t in times):.3f}ms")
        if len(sys.argv) == 2:
            arm = ROOT / "mods/020-managed-switch-files/usr/lib/gateway-failover/gf-health"
            times_arm = [invoke(port, prefix=(sys.argv[1],), binary=arm) for _ in range(10)]
            assert all(t[:2] == (0, "HEALTHY") for t in times_arm), times_arm
            print(f"UDP ARM/QEMU process+socket p50={statistics.median(t[2] for t in times_arm):.3f}ms max={max(t[2] for t in times_arm):.3f}ms")
        for state in ("DEGRADED", "UPSTREAM_DOWN", "READY", "NOT_READY"):
            publish(state)
            assert invoke(port)[:2] == (0, state)
        for bad in ("garbage", "HEALTHY extra"):
            publish(bad)
            assert invoke(port)[:2] == (0, "NOT_READY")
        for stamp in (clock_ms()-4000, clock_ms()+5000):
            publish("HEALTHY", stamp)
            assert invoke(port)[:2] == (0, "NOT_READY")
        cache.unlink()
        assert invoke(port)[:2] == (0, "NOT_READY")
        publish("HEALTHY")
        rc, _, elapsed = invoke(port, "127.0.0.3")
        assert rc == 12 and 40 <= elapsed < 300, (rc, elapsed)
        print(f"UDP unapproved source / no response: {elapsed:.3f}ms")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind((LOCAL, 0))
            sock.settimeout(.1)
            sock.sendto(b"invalid", (PEER, port))
            try:
                sock.recv(32)
                raise AssertionError("invalid query received a reply")
            except socket.timeout:
                pass
    finally:
        server.terminate()
        server.wait(timeout=2)
    # Hold an open socket without replying: a real packet-loss timeout.
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((PEER, 0))
        rc, _, elapsed = invoke(sock.getsockname()[1])
        assert rc == 12 and 40 <= elapsed < 300, (rc, elapsed)
        print(f"UDP no reply x86 process+socket: {elapsed:.3f}ms")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((PEER, 0))
        def malformed():
            _, sender = sock.recvfrom(32)
            sock.sendto(b"HEALTHY" * 10, sender)
        worker = threading.Thread(target=malformed, daemon=True)
        worker.start()
        assert invoke(sock.getsockname()[1])[0] == 11
        worker.join(timeout=1)
print("OK: native UDP health, stale cache, source filtering, invalid packets and 50ms deadline")
