#!/usr/bin/env python3
"""Compare native iperf3 JSON and AX53 collector snapshots; no network writes."""
import argparse
import json
import math
import re
import statistics
from pathlib import Path


def read_iperf(path):
    data = json.loads(path.read_text())
    if data.get("error"):
        raise ValueError(f"{path}: iperf3 reported an error")
    start = data["start"]
    config = start["test_start"]
    if config["protocol"] != "TCP":
        raise ValueError(f"{path}: TCP result required")
    end = data["end"]
    received = end["sum_received"]
    rate = float(received["bits_per_second"])
    duration = float(received["seconds"])
    if not math.isfinite(rate) or rate <= 0 or not math.isfinite(duration) or duration < 10:
        raise ValueError(f"{path}: invalid or too short measurement")
    connected = start["connected"]
    if not connected:
        raise ValueError(f"{path}: missing test endpoint")
    endpoints = {(c["remote_host"], c["remote_port"]) for c in connected}
    if len(endpoints) != 1:
        raise ValueError(f"{path}: inconsistent endpoints")
    return {
        "server": list(next(iter(endpoints))),
        "streams": int(config["num_streams"]),
        "reverse": bool(config.get("reverse", 0)),
        "duration": duration,
        "mbps": round(rate / 1e6, 2),
        "retransmits": end.get("sum_sent", {}).get("retransmits"),
    }


def read_router(path):
    raw = path.read_text()
    blocks = re.split(r"^=== sample=(\d+) uptime=([0-9.]+) [0-9.]+\s*$", raw, flags=re.M)
    samples = []
    ecm_samples = []
    for i in range(1, len(blocks), 3):
        number, uptime, body = blocks[i:i+3]
        cpu = {}
        interfaces = {}
        for line in body.splitlines():
            if re.match(r"^cpu\d+ ", line):
                name, *fields = line.split()
                cpu[name] = list(map(int, fields[:8]))
            match = re.match(r"^\s*(br-lan|eth1(?:\.(?:2|99|4094))?):\s*(.*)$", line)
            if match:
                fields = list(map(int, match[2].split()))
                if len(fields) == 16:
                    interfaces[match[1]] = fields
        journal = re.findall(r"^journal=(.+)$", body, re.M)
        if len(journal) != 1 or not cpu or not interfaces:
            raise ValueError(f"{path}: incomplete sample {number}")
        states = re.findall(r"^sample_ecm=(present|absent)$", body, re.M)
        if len(states) != 1:
            raise ValueError(f"{path}: missing or duplicate ECM sample")
        fields = dict(re.findall(r"^sample_ecm\.([\w/]+)=(\d+)$", body, re.M))
        ecm_samples.append((states[0], {k:int(v) for k,v in fields.items()}))
        samples.append((float(uptime), journal[0], cpu, interfaces))
    if len(samples) < 2:
        raise ValueError(f"{path}: need at least two router samples")
    if len({s[1] for s in samples}) != 1:
        raise ValueError(f"{path}: journal changed during measurement")
    if any(not math.isfinite(s[0]) for s in samples):
        raise ValueError(f"{path}: invalid uptime")
    load = {}
    rates = {}
    for before, after in zip(samples, samples[1:]):
        elapsed = after[0] - before[0]
        if elapsed <= 0:
            raise ValueError(f"{path}: clock regressed")
        if before[2].keys() != after[2].keys() or before[3].keys() != after[3].keys():
            raise ValueError(f"{path}: CPU/interface inventory changed")
        for name, counters in before[2].items():
            delta = [b-a for a,b in zip(counters, after[2][name])]
            if len(delta) != 8 or min(delta) < 0 or not sum(delta):
                raise ValueError(f"{path}: invalid CPU counter delta")
            load.setdefault(name, []).append(100*(sum(delta)-delta[3]-delta[4])/sum(delta))
        for name, counters in before[3].items():
            delta = [b-a for a,b in zip(counters, after[3][name])]
            if min(delta) < 0:
                raise ValueError(f"{path}: interface counter reset")
            rates.setdefault(name, []).append([delta[0]*8/elapsed/1e6, delta[8]*8/elapsed/1e6])
    states = {state for state, _ in ecm_samples}
    if len(states) != 1:
        raise ValueError(f"{path}: ECM presence changed during measurement")
    ecm_summary = {"presence": next(iter(states))}
    if states == {"present"}:
        required = {"front_end_ipv4_stop", "front_end_ipv6_stop"}
        required.update(f"ecm_nss_{af}/{field}" for af in ("ipv4","ipv6")
                        for field in ("accelerated_count","pending_accel_count","pending_decel_count"))
        if any(set(fields) != required for _, fields in ecm_samples):
            raise ValueError(f"{path}: incomplete ECM counter sample")
        for _, fields in ecm_samples:
            if fields["front_end_ipv4_stop"] != 0 or fields["front_end_ipv6_stop"] != 1:
                raise ValueError(f"{path}: unexpected ECM frontend state")
            if any(fields[k] for k in required if k.startswith("ecm_nss_ipv6/")):
                raise ValueError(f"{path}: IPv6 acceleration counter nonzero")
        ecm_summary["ipv4_peak_accelerated_count"] = max(
            fields["ecm_nss_ipv4/accelerated_count"] for _, fields in ecm_samples)
        if not ecm_summary["ipv4_peak_accelerated_count"]:
            raise ValueError(f"{path}: no accelerated IPv4 connections observed")
    return {
        "ecm_samples": ecm_summary,
        "journal": samples[0][1],
        "sample_seconds": round(samples[-1][0]-samples[0][0], 2),
        "cpu_busy_median_percent": {k: round(statistics.median(v),2) for k,v in load.items()},
        "cpu_busy_peak_percent": {k: round(max(v),2) for k,v in load.items()},
        "interface_median_mbps": {k: {"rx": round(statistics.median(x[0] for x in v),2),
                                     "tx": round(statistics.median(x[1] for x in v),2)}
                                  for k,v in rates.items()},
        "ecm_initial_observation": "present" if "ecm_debugfs=present" in raw else
                                   "absent" if "ecm_debugfs=absent" in raw else "unknown",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--normal", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"), required=True)
    parser.add_argument("--software", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"), required=True)
    parser.add_argument("--ecm", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"))
    args = parser.parse_args()
    results = {}
    try:
        for label, pair in (("normal", args.normal), ("software", args.software), ("ecm", args.ecm)):
            if pair:
                results[label] = {"iperf": read_iperf(pair[0]), "router": read_router(pair[1])}
        reference = results["normal"]["iperf"]
        for label, run in results.items():
            measured = run["iperf"]
            if any(measured[k] != reference[k] for k in ("server", "streams", "reverse")):
                raise ValueError(f"{label}: endpoint, direction or stream count differs")
            if abs(measured["duration"]-reference["duration"]) > 2:
                raise ValueError(f"{label}: measurement duration differs")
            if run["router"]["sample_seconds"] < measured["duration"] * 0.8:
                raise ValueError(f"{label}: router sampling window too short")
            expected = "stable:NORMAL" if label == "normal" else "stable:FAILOVER"
            if run["router"]["journal"] != expected:
                raise ValueError(f"{label}: unexpected journal")
            if label in ("software", "ecm") and run["router"]["ecm_samples"]["presence"] != (
                "absent" if label == "software" else "present"
            ):
                raise ValueError(f"{label}: unexpected initial ECM observation")
        software = results["software"]["iperf"]["mbps"]
        comparison = {"software_vs_normal_percent": round(100*software/reference["mbps"],2)}
        if "ecm" in results:
            ecm = results["ecm"]["iperf"]["mbps"]
            comparison.update(ecm_vs_software_percent=round(100*ecm/software,2),
                              ecm_vs_normal_percent=round(100*ecm/reference["mbps"],2))
        print(json.dumps({"runs": results, "comparison": comparison,
                          "qualification": "not-proven",
                          "limitations": "Operator must confirm synchronized wired endpoints and external isolation; counters and throughput alone do not prove safe hardware drain."}, indent=2))
    except (OSError, ValueError, KeyError, TypeError, ZeroDivisionError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
