#!/usr/bin/env python3
"""Measure a build in a dedicated Linux cgroup v2 (e.g. a Docker container).

Usage: python3 scripts/build-metrics.py OUTPUT_DIR -- make firmware ...
The output directory must not exist. Run only with non-secret command arguments.
"""
import argparse
import csv
import datetime as dt
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import time

def utc():
    return dt.datetime.now(dt.timezone.utc).isoformat()

def number(path):
    try:
        return int(path.read_text().strip())
    except (OSError, ValueError):
        return None

def counters(path):
    try:
        return {k: int(v) for k, v in
                (line.split() for line in path.read_text().splitlines())}
    except (OSError, ValueError):
        return {}

def io_counters(path):
    try:
        totals = dict.fromkeys(("rbytes", "wbytes", "rios", "wios"), 0)
        for line in path.read_text().splitlines():
            for item in line.split()[1:]:
                key, value = item.split("=")
                if key in totals:
                    totals[key] += int(value)
        return totals
    except (OSError, ValueError):
        return {}

def delta(value, base):
    return None if value is None or base is None else value - base

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument("command", nargs="+")
    args = parser.parse_args()
    if not 0.2 <= args.interval <= 60:
        parser.error("interval must be between 0.2 and 60 seconds")
    # The cgroup is deliberately explicit; never pretend host RAM is build RAM.
    cg = Path("/sys/fs/cgroup")
    if not (cg / "cgroup.controllers").exists():
        parser.error("cgroup v2 required")
    if not (cg / "cpu.stat").is_file() or not (cg / "memory.current").is_file():
        parser.error("CPU and memory counters unavailable")
    args.output.mkdir(mode=0o700, parents=True, exist_ok=False)
    fields = ["timestamp_utc", "elapsed_s", "cpu_usage_usec",
              "cpu_percent_one_core", "memory_bytes", "memory_peak_bytes",
              "swap_bytes", "pids", "read_bytes", "write_bytes",
              "read_ios", "write_ios", "oom", "oom_kill"]
    start = time.monotonic()
    started = utc()
    base_cpu = counters(cg / "cpu.stat").get("usage_usec")
    base_io = io_counters(cg / "io.stat")
    base_events = counters(cg / "memory.events")
    last_cpu, last_t = base_cpu, start
    samples = 0
    sampled_peak = 0
    rc = None
    error = None

    def sample(writer):
        nonlocal last_cpu, last_t, samples, sampled_peak
        now = time.monotonic()
        cpu = counters(cg / "cpu.stat").get("usage_usec")
        memory = number(cg / "memory.current")
        io = io_counters(cg / "io.stat")
        events = counters(cg / "memory.events")
        diff = delta(cpu, last_cpu)
        percent = None if diff is None or now <= last_t else diff / (now-last_t) / 10000
        writer.writerow({
            "timestamp_utc": utc(), "elapsed_s": round(now-start, 3),
            "cpu_usage_usec": delta(cpu, base_cpu),
            "cpu_percent_one_core": None if percent is None else round(percent, 3),
            "memory_bytes": memory, "memory_peak_bytes": number(cg / "memory.peak"),
            "swap_bytes": number(cg / "memory.swap.current"),
            "pids": number(cg / "pids.current"),
            "read_bytes": delta(io.get("rbytes"), base_io.get("rbytes")),
            "write_bytes": delta(io.get("wbytes"), base_io.get("wbytes")),
            "read_ios": delta(io.get("rios"), base_io.get("rios")),
            "write_ios": delta(io.get("wios"), base_io.get("wios")),
            "oom": delta(events.get("oom"), base_events.get("oom")),
            "oom_kill": delta(events.get("oom_kill"), base_events.get("oom_kill")),
        })
        last_cpu, last_t = cpu, now
        samples += 1
        sampled_peak = max(sampled_peak, memory or 0)

    try:
        with (args.output / "build.log").open("wb") as log, \
             (args.output / "metrics.csv").open("w", newline="") as series:
            writer = csv.DictWriter(series, fieldnames=fields)
            writer.writeheader()
            sample(writer)
            series.flush()
            process = subprocess.Popen(args.command, stdout=log, stderr=subprocess.STDOUT)
            while True:
                try:
                    rc = process.wait(timeout=args.interval)
                except subprocess.TimeoutExpired:
                    pass
                sample(writer)
                series.flush()
                if rc is not None:
                    break
    except OSError as exc:
        error = str(exc)
        rc = 125
    finally:
        elapsed = time.monotonic() - start
        total_cpu = delta(last_cpu, base_cpu)
        usage = resource.getrusage(resource.RUSAGE_CHILDREN)
        summary = {
            "schema_version": 1, "scope": "dedicated_cgroup_v2",
            "started_at_utc": started, "finished_at_utc": utc(),
            "duration_s": round(elapsed, 3), "exit_code": rc,
            "sample_interval_s": args.interval, "samples": samples,
            "cpu_seconds": None if total_cpu is None else total_cpu / 1e6,
            "average_cpu_percent_one_core": None if total_cpu is None else total_cpu / elapsed / 10000,
            "sampled_peak_memory_bytes": sampled_peak,
            "cgroup_lifetime_peak_memory_bytes": number(cg / "memory.peak"),
            "child_max_rss_kib": usage.ru_maxrss,
            "memory_limit": (cg / "memory.max").read_text().strip() if (cg / "memory.max").exists() else None,
            "cpu_limit": (cg / "cpu.max").read_text().strip() if (cg / "cpu.max").exists() else None,
            "io_delta": {k: delta(v, base_io.get(k)) for k, v in io_counters(cg / "io.stat").items()},
            "oom_delta": {k: delta(v, base_events.get(k)) for k, v in counters(cg / "memory.events").items()},
            "error": error,
        }
        (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary, indent=2), flush=True)
    return rc if rc is not None and rc >= 0 else 1

if __name__ == "__main__":
    sys.exit(main())
