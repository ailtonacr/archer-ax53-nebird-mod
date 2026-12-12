#!/usr/bin/env python3
"""Analyze externally collected isolated-bench packet captures using tshark.

No packet generation, live capture, network operations or router mutation.
The operator supplies capture paths, observation windows and exact observed
flow tuples (including NAT translation when applicable). Positive controls
are mandatory. Results describe capture evidence, not a qualification receipt.
"""
import argparse
from collections import Counter
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import sys

SCENARIOS = {
    "ipv4-forwarding": "present",
    "ipv4-firewall-deny": "absent",
    "ipv4-after-drain-deny": "absent",
    "control-vlan-isolation": "absent",
    "ipv6-isolation": "absent",
    "primary-fence": "absent",
    "post-failback-forwarding": "present",
}
IDENT = re.compile(r"[a-z][a-z0-9-]{0,63}")
HEX = re.compile(r"[0-9a-f]{64}")
FIELDS = ("frame.number", "frame.time_epoch", "frame.len")
MAX_CASES = 128
MAX_CAPTURES = 32


def require(condition, message):
    if not condition:
        raise ValueError(message)


def object_unique(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, f"duplicate JSON field: {key}")
        obj[key] = value
    return obj


def keys(obj, required, optional=()):
    require(isinstance(obj, dict), "expected JSON object")
    require(set(required) <= set(obj) <= set(required) | set(optional),
            "unexpected or missing object fields")


def name(value):
    require(isinstance(value, str) and IDENT.fullmatch(value), "invalid evidence identifier")
    return value


def decimal(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,9})?", value),
            "expected decimal capture epoch string")
    return Decimal(value)


def number(value, lower, upper):
    require(type(value) is int and lower <= value <= upper, "invalid numeric evidence field")
    return value


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for data in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(data)
    return h.hexdigest()


@dataclass(frozen=True)
class Window:
    start: Decimal
    end: Decimal

    @classmethod
    def parse(cls, value):
        keys(value, ("start_epoch", "end_epoch"))
        start, end = decimal(value["start_epoch"]), decimal(value["end_epoch"])
        require(0 < end - start <= 3600, "invalid observation window")
        return cls(start, end)

    def display_filter(self):
        return f"frame.time_epoch >= {self.start:f} && frame.time_epoch <= {self.end:f}"


@dataclass(frozen=True)
class Capture:
    identifier: str
    path: Path
    digest: str
    vantage: str

    @classmethod
    def parse(cls, identifier, data, root):
        keys(data, ("file", "sha256", "vantage"))
        require(isinstance(data["file"], str), "capture path must be a string")
        relative = Path(data["file"])
        require(not relative.is_absolute() and ".." not in relative.parts and relative.parts,
                "capture must be relative to manifest")
        path = root / relative
        require(stat.S_ISREG(path.lstat().st_mode), "capture is not a regular file")
        for parent in path.parents:
            if parent == root:
                break
            require(stat.S_ISDIR(parent.lstat().st_mode), "invalid capture parent")
        require(isinstance(data["sha256"], str) and HEX.fullmatch(data["sha256"]),
                "expected capture SHA256")
        digest = sha(path)
        require(digest == data["sha256"], f"capture hash mismatch: {identifier}")
        return cls(name(identifier), path, digest, name(data["vantage"]))


@dataclass(frozen=True)
class Flow:
    source: str
    destination: str
    protocol: str
    source_port: int | None
    destination_port: int | None
    vlan: int | None

    @classmethod
    def parse(cls, data):
        keys(data, ("source", "destination", "protocol"),
             ("source_port", "destination_port", "vlan"))
        source, destination = (ipaddress.ip_address(data[key])
                               for key in ("source", "destination"))
        require("%" not in str(source) and "%" not in str(destination), "scoped IP is not a capture tuple")
        require(source.version == destination.version and source != destination,
                "inconsistent flow family or endpoint")
        protocol = data["protocol"]
        require(protocol in ("tcp", "udp", "icmp", "icmpv6"), "unsupported flow protocol")
        if protocol in ("tcp", "udp"):
            require("source_port" in data and "destination_port" in data,
                    "transport flow requires exact ports at the observation point")
            src_port = number(data["source_port"], 1, 65535)
            dst_port = number(data["destination_port"], 1, 65535)
        else:
            require("source_port" not in data and "destination_port" not in data,
                    "ICMP does not have transport ports")
            require(protocol == ("icmp" if source.version == 4 else "icmpv6"),
                    "ICMP family mismatch")
            src_port = dst_port = None
        vlan = number(data["vlan"], 1, 4094) if "vlan" in data else None
        return cls(str(source), str(destination), protocol, src_port, dst_port, vlan)

    def display_filter(self):
        family = "ip" if ipaddress.ip_address(self.source).version == 4 else "ipv6"
        terms = [f"{family}.src == {self.source}", f"{family}.dst == {self.destination}"]
        if self.protocol in ("tcp", "udp"):
            terms.extend([f"{self.protocol}.srcport == {self.source_port}",
                          f"{self.protocol}.dstport == {self.destination_port}"])
        elif self.protocol == "icmp":
            # Only echo requests; exclude errors containing a quoted IP tuple.
            terms.append("icmp.type == 8")
        else:
            terms.append("icmpv6.type == 128")
        if self.vlan is not None:
            terms.append(f"vlan.id == {self.vlan}")
        return " && ".join(terms)


@dataclass(frozen=True)
class Observation:
    capture: str
    flow: Flow

    @classmethod
    def parse(cls, data, captures):
        keys(data, ("capture", "flow"))
        identifier = name(data["capture"])
        require(identifier in captures, "unknown capture")
        return cls(identifier, Flow.parse(data["flow"]))


class Analyzer:
    def __init__(self, captures):
        self.captures = captures
        self.cache = {}

    def count(self, capture_id, window, flow=None):
        capture = self.captures[capture_id]
        condition = window.display_filter()
        if flow is not None:
            condition += " && (" + flow.display_filter() + ")"
        cache_key = (capture_id, condition)
        if cache_key in self.cache:
            return self.cache[cache_key]
        command = ["tshark", "-n", "-r", str(capture.path), "-Y", condition,
                   "-T", "fields", "-E", "separator=/t", "-E", "occurrence=f"]
        for field in FIELDS:
            command.extend(["-e", field])
        # Only aggregate frame metadata. Never export payloads or credentials.
        with tempfile.TemporaryFile(mode="w+b") as output, tempfile.TemporaryFile(mode="w+b") as errors:
            subprocess.run(command, stdout=output, stderr=errors, timeout=120, check=True)
            require(output.tell() <= 64 * 1024 * 1024, "capture query result too large")
            output.seek(0)
            rows = output.read().decode("utf-8").splitlines()
        count, size, first, last, previous = 0, 0, None, None, 0
        for line in rows:
            fields = line.split("\t")
            require(len(fields) == 3 and fields[0].isdigit() and fields[2].isdigit(),
                    "invalid tshark frame metadata")
            index, timestamp, length = int(fields[0]), decimal(fields[1]), int(fields[2])
            require(index > previous and window.start <= timestamp <= window.end and length > 0,
                    "inconsistent packet record")
            previous = index
            first = timestamp if first is None else min(first, timestamp)
            last = timestamp if last is None else max(last, timestamp)
            count += 1
            size += length
        summary = {"frames": count, "wire_bytes": size,
                   "first_epoch": str(first) if first is not None else None,
                   "last_epoch": str(last) if last is not None else None}
        self.cache[cache_key] = summary
        return summary

    def check_case(self, case):
        keys(case, ("id", "scenario", "window", "sender", "receiver",
                    "sender_control", "receiver_control"),
             ("min_sender_frames", "min_receiver_frames"))
        identifier = name(case["id"])
        scenario = case["scenario"]
        require(scenario in SCENARIOS, "unknown physical scenario")
        expectation = SCENARIOS[scenario]
        window = Window.parse(case["window"])
        tx, rx, tx_control, rx_control = (
            Observation.parse(case[key], self.captures)
            for key in ("sender", "receiver", "sender_control", "receiver_control"))
        require(tx.capture != rx.capture, "independent observation points required")
        require(self.captures[tx.capture].vantage != self.captures[rx.capture].vantage,
                "sender and receiver vantage must differ")
        require(tx_control.capture == tx.capture and rx_control.capture == rx.capture,
                "positive controls must use the same observation points")
        require(tx_control.flow != tx.flow and rx_control.flow != rx.flow,
                "positive controls must be distinct from candidate flows")
        min_tx = number(case.get("min_sender_frames", 3), 1, 100000)
        min_rx = number(case.get("min_receiver_frames", 1), 1, 100000)
        families = (ipaddress.ip_address(tx.flow.source).version,
                    ipaddress.ip_address(rx.flow.source).version)
        if scenario == "ipv6-isolation":
            require(families == (6, 6), "IPv6 evidence requires IPv6 tuples")
        elif scenario.startswith("ipv4-"):
            require(families == (4, 4), "IPv4 evidence requires IPv4 tuples")
        if scenario == "control-vlan-isolation":
            require(tx.flow.vlan is not None, "control source VLAN must be explicit")
        # NAT can change source address/port, but it must not change transport
        # family, protocol or remote service endpoint for this evidence.
        require(tx.flow.protocol == rx.flow.protocol and
                tx.flow.destination == rx.flow.destination and
                tx.flow.destination_port == rx.flow.destination_port,
                "unrelated flow tuples")
        sent = self.count(tx.capture, window, tx.flow)
        received = self.count(rx.capture, window, rx.flow)
        tx_ok = self.count(tx_control.capture, window, tx_control.flow)
        rx_ok = self.count(rx_control.capture, window, rx_control.flow)
        observed_sender = self.count(tx.capture, window)
        observed_receiver = self.count(rx.capture, window)
        adequate = sent["frames"] >= min_tx and tx_ok["frames"] > 0 and rx_ok["frames"] > 0
        if expectation == "absent" and received["frames"] > 0:
            status = "unexpected-packets-observed"
        elif not adequate:
            status = "incomplete"
        elif expectation == "absent":
            status = "consistent-with-isolation"
        elif received["frames"] >= min_rx:
            status = "forwarding-observed"
        else:
            status = "forwarding-not-observed"
        return {"id": identifier, "scenario": scenario, "expected": expectation,
                "status": status, "window": {"start": str(window.start), "end": str(window.end)},
                "sender_capture": tx.capture, "receiver_capture": rx.capture,
                "sender_flow": sent, "receiver_flow": received,
                "sender_positive_control": tx_ok, "receiver_positive_control": rx_ok,
                "sender_all_frames": observed_sender["frames"],
                "receiver_all_frames": observed_receiver["frames"]}


def coverage(reports):
    """A complete matrix requires every scenario and no failed case."""
    successful = {"consistent-with-isolation", "forwarding-observed"}
    observed = {case["scenario"] for case in reports if case["status"] in successful}
    missing = sorted(set(SCENARIOS) - observed)
    failures = sorted(case["id"] for case in reports if case["status"] not in successful)
    return {
        "missing_scenarios": missing,
        "failed_cases": failures,
        "coverage_complete": not missing and not failures,
    }


def analyze(manifest):
    root = manifest.resolve(strict=True).parent
    with manifest.open("rb") as stream:
        raw = stream.read(1024 * 1024 + 1)
    require(len(raw) <= 1024 * 1024, "manifest too large")
    data = json.loads(raw, object_pairs_hook=object_unique)
    keys(data, ("schema", "captures", "cases"))
    require(type(data["schema"]) is int and data["schema"] == 1, "unsupported schema")
    require(isinstance(data["captures"], dict) and 2 <= len(data["captures"]) <= MAX_CAPTURES,
            "invalid capture count")
    captures = {identifier: Capture.parse(identifier, value, root)
                for identifier, value in data["captures"].items()}
    require(len({capture.digest for capture in captures.values()}) == len(captures),
            "duplicate capture contents cannot establish independent observation")
    require(isinstance(data["cases"], list) and 1 <= len(data["cases"]) <= MAX_CASES,
            "invalid case count")
    analyzer = Analyzer(captures)
    reports = [analyzer.check_case(case) for case in data["cases"]]
    require(len({case["id"] for case in reports}) == len(reports), "duplicate case IDs")
    for capture in captures.values():
        require(sha(capture.path) == capture.digest, "capture changed during analysis")
    return {
        "schema": 1, "manifest_sha256": hashlib.sha256(raw).hexdigest(),
        "captures": {identifier: {"sha256": capture.digest, "vantage": capture.vantage}
                     for identifier, capture in captures.items()},
        "cases": reports, "status_counts": dict(Counter(case["status"] for case in reports)),
        **coverage(reports),
        "qualification": "not-proven",
        "limitations": [
            "Capture placement, clock synchronization, packet drops and physical isolation require independent operator evidence.",
            "A zero receiver count is only consistent with isolation in the specified capture window.",
            "No automatic authorization, offload policy change or production reconnection follows from this report."
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    args = parser.parse_args()
    if not shutil.which("tshark"):
        parser.error("native tshark required to read existing pcap/pcapng files")
    try:
        report = analyze(args.manifest)
        print(json.dumps(report, indent=2))
    except (OSError, ValueError, KeyError, TypeError, InvalidOperation, subprocess.SubprocessError) as exc:
        print(f"capture evidence incomplete: {exc}", file=sys.stderr)
        return 1
    # Successful observations in a subset do not establish a complete
    # qualification matrix. Even a complete matrix remains not-proven.
    return 0 if report["coverage_complete"] else 1


if __name__ == "__main__":
    sys.exit(main())
