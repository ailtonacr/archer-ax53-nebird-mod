#!/usr/bin/env python3
"""Compare native iperf3 JSON and AX53 collector snapshots; no network writes."""
import argparse
import json
import math
import re
import statistics
from pathlib import Path

BOOT = r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"
MODULE_SHA = "92fb905d00b98b60e4797bf5b80a6c3b42bc0036b83868b2117c5ab01079db52"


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
    clients = {c["local_host"] for c in connected}
    streams = int(config["num_streams"])
    if len(endpoints) != 1 or len(clients) != 1 or not 1 <= streams <= 128 or len(connected) != streams:
        raise ValueError(f"{path}: inconsistent endpoints")
    return {
        "server": list(next(iter(endpoints))),
        "streams": streams,
        "client": next(iter(clients)),
        "reverse": bool(config.get("reverse", 0)),
        "duration": duration,
        "mbps": round(rate / 1e6, 2),
        "retransmits": end.get("sum_sent", {}).get("retransmits"),
    }


def capture_identity(header):
    identity = {}
    for key, pattern in (("build", r"[0-9]+"), ("git_commit", r"[0-9a-f]{40}"),
                         ("git_tree", r"[0-9a-f]{40}"), ("kernel", r"4\.4\.60"),
                         ("boot_id", BOOT)):
        values = re.findall(r"^" + key + r"=(.*)$", header, re.M)
        if len(values) != 1 or not re.fullmatch(pattern, values[0]):
            raise ValueError(f"missing or invalid router identity: {key}")
        identity[key] = values[0]
    modules = re.findall(r"^([0-9a-f]{64})\s+/lib/modules/4\.4\.60/ecm\.ko$", header, re.M)
    if modules != [MODULE_SHA]:
        raise ValueError("missing or mismatched stock ECM module hash")
    identity["ecm_module_sha256"] = modules[0]
    return identity


def counter_map(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate counter: {key}")
        result[key] = int(value)
    return result


def read_router(path):
    raw = path.read_text()
    blocks = re.split(r"^=== sample=(\d+) uptime=([0-9.]+) [0-9.]+\s*$", raw, flags=re.M)
    identity = capture_identity(blocks[0])
    samples = []
    ecm_samples = []
    for i in range(1, len(blocks), 3):
        number, uptime, body = blocks[i:i+3]
        if int(number) != len(samples) + 1:
            raise ValueError(f"{path}: non-contiguous sample sequence")
        if re.findall(r"^sample_boot_id=(.*)$", body, re.M) != [identity["boot_id"]]:
            raise ValueError(f"{path}: router reboot or missing boot identity")
        cpu = {}
        interfaces = {}
        for line in body.splitlines():
            if re.match(r"^cpu\d+ ", line):
                name, *fields = line.split()
                if name in cpu or len(fields) < 8 or not all(x.isdecimal() for x in fields[:8]):
                    raise ValueError(f"{path}: malformed or duplicate CPU counters")
                cpu[name] = list(map(int, fields[:8]))
            match = re.match(r"^\s*(br-lan|eth1(?:\.(?:2|99|4094))?):\s*(.*)$", line)
            if match:
                fields = list(map(int, match[2].split()))
                if len(fields) != 16 or min(fields) < 0 or match[1] in interfaces:
                    raise ValueError(f"{path}: malformed or duplicate interface counters")
                interfaces[match[1]] = fields
        journal = re.findall(r"^journal=(.+)$", body, re.M)
        if len(journal) != 1 or not cpu or not interfaces:
            raise ValueError(f"{path}: incomplete sample {number}")
        states = re.findall(r"^sample_ecm=(present|absent)$", body, re.M)
        if len(states) != 1:
            raise ValueError(f"{path}: missing or duplicate ECM sample")
        fields = counter_map(re.findall(r"^sample_ecm\.([\w/]+)=(\d+)$", body, re.M))
        if states[0] == "absent" and fields:
            raise ValueError(f"{path}: counters present despite absent ECM")
        ecm_samples.append((states[0], fields))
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
        if not 0 < elapsed <= 5:
            raise ValueError(f"{path}: clock regression or sampling gap")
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
        "identity": identity,
        "sample_count": len(samples),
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


def read_lab(path):
    """Read isolated trial evidence without treating it as a production receipt."""
    raw = path.read_text()
    phases = re.split(r"^ecm_lab_phase=([a-z0-9-]+)$", raw, flags=re.M)
    names = phases[1::2]
    identity = {}
    for key, pattern in (
        ("boot", r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"),
        ("build", r"[0-9]+"),
        ("git_commit", r"[0-9a-f]{40}"),
        ("git_tree", r"[0-9a-f]{40}"),
        ("kernel", r"4\.4\.60"),
        ("module_sha256", r"92fb905d00b98b60e4797bf5b80a6c3b42bc0036b83868b2117c5ab01079db52"),
    ):
        values = re.findall(r"^ecm_lab_" + key + "=(" + pattern + r")$", phases[0], re.M)
        if len(values) != 1:
            raise ValueError(f"{path}: missing or invalid lab {key}")
        identity[key] = values[0]
    durations = re.findall(r"^ecm_lab_seconds=(\d+)$", raw, re.M)
    exits = re.findall(r"^ecm_lab_exit_rc=(\d+)$", raw, re.M)
    if len(durations) != 1 or exits != ["0"]:
        raise ValueError(f"{path}: incomplete or failed isolated trial")
    seconds = int(durations[0])
    expected = ["initial-drain"] + (["ipv4-trial"] if seconds else []) + ["final-drain"]
    if not 0 <= seconds <= 60 or names != expected:
        raise ValueError(f"{path}: invalid isolated trial sequence")
    records = dict(zip(names, phases[2::2]))
    drains = {}
    for phase in ("initial-drain", "final-drain"):
        body = records[phase]
        elapsed = re.findall(r"^ecm_drain_elapsed_ms=(\d+)$", body, re.M)
        rc = re.findall(r"^ecm_drain_rc=(\d+)$", body, re.M)
        failure = re.findall(r"^ecm_drain_failure=(.*)$", body, re.M)
        if len(elapsed) != 1 or rc != ["0"] or failure != ["none"]:
            raise ValueError(f"{path}: unverified or inconsistent {phase}")
        drains[phase] = int(elapsed[0])
        # The bounded invocation is six seconds plus short termination
        # and scheduling overhead. This is an evidence plausibility check.
        if not 0 <= drains[phase] <= 7000:
            raise ValueError(f"{path}: implausible {phase} duration")
    if re.findall(r"^ecm_lab_final_counters=(\w+)$", records["final-drain"], re.M) != ["drained"]:
        raise ValueError(f"{path}: final counters not drained")
    peak = None
    samples = 0
    observed_span = None
    elapsed_ms = None
    if seconds:
        trial = records["ipv4-trial"]
        starts = re.findall(r"^ecm_lab_trial_start=([0-9]+(?:\.[0-9]+)?)$", trial, re.M)
        elapsed = re.findall(r"^ecm_lab_trial_elapsed_ms=([0-9]+)$", trial, re.M)
        if len(starts) != 1 or len(elapsed) != 1:
            raise ValueError(f"{path}: missing trial timing boundaries")
        start = float(starts[0])
        elapsed_ms = int(elapsed[0])
        if not math.isfinite(start) or not seconds * 1000 <= elapsed_ms <= seconds * 1000 + 5000:
            raise ValueError(f"{path}: implausible trial duration")
        samples_text = re.sub(r"^ecm_lab_trial_elapsed_ms=[0-9]+$\n?", "", trial, flags=re.M)
        blocks = re.split(r"^trial_uptime=([0-9.]+)$", samples_text, flags=re.M)
        times = []
        counts = []
        required = {"front_end_ipv4_stop", "front_end_ipv6_stop"}
        required.update(f"{af}.{field}" for af in ("ipv4", "ipv6")
                        for field in ("accelerated_count", "pending_accel_count", "pending_decel_count"))
        for stamp, body in zip(blocks[1::2], blocks[2::2]):
            times.append(float(stamp))
            if re.findall(r"^ecm_observation=(.+)$", body, re.M) != ["ipv4-enabled"]:
                raise ValueError(f"{path}: unknown trial observation")
            pairs = re.findall(r"^([\w.]+)=(\d+)$", body, re.M)
            fields = {key: int(value) for key, value in pairs}
            if len(pairs) != len(fields) or set(fields) != required:
                raise ValueError(f"{path}: incomplete or duplicate trial counters")
            if fields["front_end_ipv4_stop"] != 0 or fields["front_end_ipv6_stop"] != 1:
                raise ValueError(f"{path}: invalid trial frontend state")
            if any(value for key, value in fields.items() if key.startswith("ipv6.")):
                raise ValueError(f"{path}: IPv6 acceleration observed")
            counts.append(fields["ipv4.accelerated_count"])
        if not times or any(not math.isfinite(t) for t in times) or any(
            b <= a for a, b in zip(times, times[1:])
        ):
            raise ValueError(f"{path}: missing or invalid trial timestamps")
        end = start + elapsed_ms / 1000
        if times[0] < start or times[-1] > end:
            raise ValueError(f"{path}: samples outside trial boundaries")
        # The observer itself is bounded to 2.2s and sleeps one second
        # between samples. Require continuous coverage including the
        # edges; a single sample cannot stand for a long trial.
        gaps = [times[0] - start, *[b - a for a, b in zip(times, times[1:])],
                end - times[-1]]
        if max(gaps) > 5:
            raise ValueError(f"{path}: gap in isolated trial evidence")
        if seconds >= 10 and len(times) < 2:
            raise ValueError(f"{path}: too few trial samples")
        observed_span = round(times[-1] - times[0], 3)
        samples, peak = len(counts), max(counts)
    return {"identity": identity, "trial_seconds": seconds, "samples": samples,
            "trial_elapsed_ms": elapsed_ms, "observed_sample_span_seconds": observed_span,
            "ipv4_peak_accelerated_count": peak, "drain_elapsed_ms": drains,
            "qualification": "not-proven",
            "limitations": "Counters and native drain status are not external datapath or fencing proof."}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--normal", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"))
    parser.add_argument("--software", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"))
    parser.add_argument("--ecm", nargs=2, type=Path, metavar=("IPERF_JSON", "ROUTER_LOG"))
    parser.add_argument("--lab-log", type=Path, help="Analyze an isolated trial log only")
    args = parser.parse_args()
    if args.lab_log:
        if args.normal or args.software or args.ecm:
            parser.error("--lab-log cannot be combined with throughput comparisons")
        try:
            print(json.dumps(read_lab(args.lab_log), indent=2))
        except (OSError, ValueError, KeyError, TypeError) as exc:
            parser.error(str(exc))
        return
    if not args.normal or not args.software:
        parser.error("--normal and --software are required for throughput comparison")
    results = {}
    try:
        for label, pair in (("normal", args.normal), ("software", args.software), ("ecm", args.ecm)):
            if pair:
                results[label] = {"iperf": read_iperf(pair[0]), "router": read_router(pair[1])}
        reference = results["normal"]["iperf"]
        reference_identity = results["normal"]["router"]["identity"]
        for label, run in results.items():
            measured = run["iperf"]
            if any(measured[k] != reference[k] for k in ("server", "client", "streams", "reverse")):
                raise ValueError(f"{label}: client/server endpoint, direction or stream count differs")
            identity = run["router"]["identity"]
            if any(identity[k] != reference_identity[k] for k in
                   ("build", "git_commit", "git_tree", "kernel", "ecm_module_sha256")):
                raise ValueError(f"{label}: firmware or stock engine differs")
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
