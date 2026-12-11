#!/usr/bin/env python3
"""Summarize actual AX53 transition telemetry and external client observations.

Reports incomplete captures, successful transactions, compensated returns,
scheduler delays and external outage intervals separately. Does not alter
the router or authorize installation. Inputs are captured logs, not mocks.
"""
import argparse
from collections import Counter, defaultdict
import csv
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
import hashlib
import json
from pathlib import Path
import re
import statistics
import sys

BASE = ("ts", "op", "phase", "step", "rc", "elapsed_ms")
TOKEN = re.compile(r"[A-Za-z0-9_.:-]+")
STEPS = {
    "takeover": [
        ("takeover", name) for name in (
            "primary-layout", "local-services-off", "snapshot-profile",
            "prepare-firewall", "fence-primary", "verify-fenced",
            "enable-local-wan", "verify-fenced", "claim-gateway",
            "start-routing", "start-dns-dhcp")
    ] + [("verify-takeover", "verify-fenced"),
         ("verify-takeover", "verify-local-gateway")],
    "return": [
        ("return", name) for name in (
            "verify-fenced", "verify-return-source", "primary-ready-isolated",
            "stop-dns-dhcp", "stop-routing", "disable-local-wan",
            "release-gateway", "local-services-off", "verify-fenced")
    ] + [("finish-return", "open-primary-wan-test"),
         ("finish-return", "verify-primary-wan"),
         ("finish-return", "reconnect-primary"),
         ("verify-return", "local-services-off"),
         ("verify-return", "primary-layout"),
         ("finish-return", "verify-primary-forwarding")],
}
RESTORE = [("compensate", "recover-return-fence")] + [
    ("restore-fallback", name) for name in (
        "verify-isolated-layout", "local-services-off", "restore-firewall",
        "restore-local-wan", "restore-gateway", "restore-routing",
        "restore-dns-dhcp")
] + [("verify-takeover", "verify-fenced"),
     ("verify-takeover", "verify-local-gateway")]
TRANSITION_OPS = {op for sequence in STEPS.values() for op, _ in sequence}
TRANSITION_OPS.update(op for op, _ in RESTORE)
GOALS = {"takeover": (15000, 8000), "return": (20000, 10000)}


def integer(value, label):
    if not re.fullmatch(r"[0-9]{1,12}", value):
        raise ValueError(f"invalid {label}")
    return int(value)


def stamp(value):
    if not re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,9})?", value):
        raise ValueError("invalid monotonic timestamp")
    return int(Decimal(value) * 1000)


@dataclass(frozen=True)
class Event:
    line: int
    at_ms: int
    op: str
    phase: str
    step: str
    rc: str
    duration: int
    fields: dict

    @property
    def pair(self):
        return self.op, self.step

    @property
    def success(self):
        return self.rc == "0"


def event(line, number):
    parts = line.split()
    if len(parts) < len(BASE):
        raise ValueError("short telemetry record")
    base, extra = {}, {}
    for index, item in enumerate(parts):
        key, sep, value = item.partition("=")
        if not sep or not TOKEN.fullmatch(key) or not TOKEN.fullmatch(value):
            raise ValueError("malformed telemetry field")
        if index < len(BASE):
            if key != BASE[index]:
                raise ValueError("unexpected telemetry prefix")
            base[key] = value
        else:
            if key in extra:
                raise ValueError("duplicate telemetry extension")
            # Native monitor samples intentionally repeat phase in the
            # extension. Failed summaries can repeat rc for adapter status.
            extra[key] = value
    return Event(number, stamp(base["ts"]), base["op"], base["phase"],
                 base["step"], base["rc"], integer(base["elapsed_ms"], "duration"), extra)


def read_telemetry(path):
    with path.open("rb") as stream:
        data = stream.read(64 * 1024 * 1024 + 1)
    if len(data) > 64 * 1024 * 1024:
        raise ValueError("telemetry capture exceeds supported size")
    segments, errors, current = [], [], []
    for number, line in enumerate(data.decode("utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            record = event(line, number)
        except ValueError as exc:
            errors.append({"line": number, "error": str(exc)})
            if current:
                segments.append(current)
                current = []
            continue
        if current and record.at_ms < current[-1].at_ms:
            segments.append(current)
            current = []
        current.append(record)
    if current:
        segments.append(current)
    return segments, errors, hashlib.sha256(data).hexdigest()


def stats(values):
    if not values:
        return None
    ordered = sorted(values)
    percentile = lambda p: ordered[max(0, (len(ordered) * p + 99) // 100 - 1)]
    return {"count": len(ordered), "min": ordered[0],
            "median": statistics.median(ordered), "p95": percentile(95),
            "max": ordered[-1]}


def decision_context(records, start, direction):
    # Search only the contiguous monitor history immediately before the
    # journal intent. Never interpret the first captured down as actual loss.
    decision = None
    samples = []
    probe = "down" if direction == "takeover" else "ready"
    for entry in reversed(records[:start]):
        if entry.phase == "summary" or (
            entry.op == "durability" and entry.phase == "journal"
            and entry.step.startswith("journal-write:pending:")
        ):
            break
        if decision is None:
            if entry.op == "monitor" and entry.phase == "decision" and entry.step == direction:
                decision = entry
            continue
        if entry.op == "monitor" and entry.phase == "scheduler":
            break
        if entry.op == "monitor" and entry.phase == "sample":
            if entry.step != probe:
                break
            samples.append(entry)
    if decision is None:
        return {"source": "manual-or-not-captured"}
    samples.reverse()
    count = integer(decision.fields.get("samples", "0"), "sample count")
    window = integer(decision.fields.get("elapsed_window_ms", "0"), "decision window")
    return {
        "source": "automatic",
        "decision_at_ms": decision.at_ms,
        "reported_samples": count,
        "reported_window_ms": window,
        "captured_consecutive_samples": len(samples),
        "first_observed_to_decision_ms": (
            decision.at_ms - samples[0].at_ms if samples else None),
        "sequence_complete": bool(samples) and count > 0 and len(samples) >= count
            and [integer(item.rc, "sample index") for item in samples] ==
                [min(index, count) for index in range(1, len(samples) + 1)]
            and samples[-1].rc == str(count),
        "scheduler_delay_ms": stats([
            integer(item.fields["scheduler_delay_ms"], "scheduler delay")
            for item in samples if "scheduler_delay_ms" in item.fields
        ]),
    }


def sequence_status(direction, steps, summary, final):
    expected = STEPS[direction]
    pairs = [entry.pair for entry in steps]
    code = summary.rc if summary else None
    expected_final = "stable:FAILOVER" if direction == "takeover" else "stable:NORMAL"
    if code == "0" and pairs == expected and all(entry.success for entry in steps) and final == expected_final:
        return "complete-success"
    if code == "42" and direction == "return":
        first_failed = next((i for i, entry in enumerate(steps) if not entry.success), None)
        if first_failed is not None:
            before = steps[:first_failed + 1]
            after = steps[first_failed + 1:]
            if ([entry.pair for entry in before] == expected[:len(before)]
                and [entry.pair for entry in after] == RESTORE
                and all(entry.success for entry in after) and final == "stable:FAILOVER"):
                return "complete-compensated"
        return "compensation-unverified"
    if code and code not in ("0", "42"):
        return "reported-failed"
    return "incomplete"


def report_transition(records, start, end, direction, summary):
    chunk = records[start:end]
    steps = [entry for entry in chunk if entry.op in TRANSITION_OPS
             and entry.phase != "summary"]
    final = None
    for entry in chunk:
        if entry.op == "durability" and entry.phase == "journal" and entry.success:
            final = entry.step.removeprefix("journal-write:")
    status = sequence_status(direction, steps, summary, final)
    result = {"direction": direction, "status": status,
              "start_line": records[start].line,
              "end_line": chunk[-1].line,
              "journal": final,
              "decision": decision_context(records, start, direction),
              "steps": [{"op": item.op, "step": item.step,
                         "phase": item.phase, "rc": item.rc,
                         "elapsed_ms": item.duration} for item in steps]}
    totals = defaultdict(int)
    for item in steps:
        totals[item.phase] += item.duration
    result["step_duration_by_phase_ms"] = dict(totals)
    result["asic_readback_ms"] = stats([item.duration for item in chunk
                                      if item.op == "asic" and item.phase == "readback"])
    if summary:
        total = summary.duration
        internal = integer(summary.fields["internal_outage_est_ms"], "internal outage") \
            if "internal_outage_est_ms" in summary.fields else None
        result.update(total_ms=total, internal_outage_est_ms=internal,
                      summary_rc=summary.rc, summary_at_ms=summary.at_ms)
        limit, internal_limit = GOALS[direction]
        timing_errors = []
        span = summary.at_ms - records[start].at_ms
        if total <= 0:
            timing_errors.append("zero-or-missing-total")
        if span > total + 10:
            timing_errors.append("capture-span-exceeds-total")
        if any(item.at_ms == 0 for item in chunk):
            timing_errors.append("zero-clock-observation")
        # Journal, verification and outer setup are included in total.
        # The sequential platform steps cannot occupy more than total.
        if sum(item.duration for item in steps) > total + 10 * len(steps):
            timing_errors.append("step-durations-exceed-total")
        if internal is None:
            timing_errors.append("internal-outage-missing")
        elif internal > total:
            timing_errors.append("internal-outage-exceeds-total")
        if "prep_ms" in summary.fields and "verify_ms" in summary.fields:
            prep = integer(summary.fields["prep_ms"], "preparation")
            verify = integer(summary.fields["verify_ms"], "verification")
            compensate = integer(summary.fields.get("compensate_ms", "0"), "compensation")
            if internal is not None and prep + internal + verify + compensate > total + 10 * (len(steps) + 4):
                timing_errors.append("phase-accounting-exceeds-total")
        timing_valid = not timing_errors and status == "complete-success"
        result["timing_evidence"] = {
            "status": "consistent" if timing_valid else "incomplete-or-inconsistent",
            "errors": timing_errors,
            "journal_to_summary_ms": span,
        }
        result["timing_targets"] = {
            "controller_total_ms": limit, "controller_internal_ms": internal_limit,
            "total_within_target": total <= limit if timing_valid else None,
            "internal_within_target": internal <= internal_limit if timing_valid else None,
        }
    return result


def analyze_segment(records):
    transitions, pending = [], None
    orphan_summaries = 0
    for index, entry in enumerate(records):
        if entry.op == "durability" and entry.phase == "journal" and entry.success:
            for direction in STEPS:
                if entry.step == "journal-write:pending:" + direction:
                    if pending:
                        transitions.append(report_transition(records, pending[0], index,
                                                             pending[1], None))
                    pending = (index, direction)
        if entry.phase == "summary" and entry.op in STEPS:
            if pending and entry.op == pending[1]:
                transitions.append(report_transition(records, pending[0], index + 1,
                                                     pending[1], entry))
                pending = None
            else:
                orphan_summaries += 1
    if pending:
        transitions.append(report_transition(records, pending[0], len(records), pending[1], None))
    samples = [item for item in records if item.op == "monitor" and item.phase == "sample"]
    return {
        "first_line": records[0].line, "last_line": records[-1].line,
        "duration_ms": records[-1].at_ms - records[0].at_ms,
        "probe_counts": dict(Counter(item.step for item in samples)),
        "probe_duration_ms": {kind: stats([x.duration for x in samples if x.step == kind])
                              for kind in sorted({x.step for x in samples})},
        "scheduler_gaps": sum(item.op == "monitor" and item.phase == "scheduler" for item in records),
        "orphan_summaries": orphan_summaries, "transitions": transitions,
    }


def read_external(path, max_gap):
    """Read a wired observer's monotonic CSV: timestamp_ms,probe,result.

    Result must be ok/down/unknown. Unknown samples and excessive sampling
    gaps censor the interval; loss cannot be inferred between them.
    """
    series = defaultdict(list)
    with path.open(newline="", encoding="utf-8") as stream:
        reader = csv.DictReader(stream)
        if reader.fieldnames != ["timestamp_ms", "probe", "result"]:
            raise ValueError("external observation CSV schema mismatch")
        for row in reader:
            ts = integer(row["timestamp_ms"], "external timestamp")
            probe = row["probe"]
            state = row["result"]
            if probe not in ("gateway", "dns", "internet") or state not in ("ok", "down", "unknown"):
                raise ValueError("invalid external observation")
            seq = series[probe]
            if seq and ts <= seq[-1][0]:
                raise ValueError("external timestamps regressed")
            seq.append((ts, state))
    output = {}
    for probe, seq in series.items():
        intervals = []
        last_ok, first_down, last_down = None, None, None
        previous = None
        for ts, state in seq:
            gap = previous is not None and ts - previous > max_gap
            previous = ts
            if gap or state == "unknown":
                if first_down is not None:
                    intervals.append({"first_down_ms": first_down, "last_down_ms": last_down,
                                      "observed_down_span_ms": last_down - first_down, "conditional_upper_ms": None})
                last_ok = first_down = last_down = None
                if state == "unknown":
                    continue
            if state == "down":
                if first_down is None:
                    first_down = ts
                last_down = ts
            elif state == "ok":
                if first_down is not None:
                    intervals.append({
                        "first_down_ms": first_down, "last_down_ms": last_down,
                        "next_ok_ms": ts, "previous_ok_ms": last_ok,
                        "observed_down_span_ms": last_down - first_down,
                        "conditional_upper_ms": ts - last_ok if last_ok is not None else None,
                    })
                    first_down = last_down = None
                last_ok = ts
        if first_down is not None:
            intervals.append({"first_down_ms": first_down, "last_down_ms": last_down,
                              "observed_down_span_ms": last_down - first_down, "conditional_upper_ms": None})
        output[probe] = {"samples": len(seq), "counts": dict(Counter(s for _, s in seq)),
                         "intervals": intervals}
    if not output:
        raise ValueError("empty external capture")
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("telemetry", type=Path)
    parser.add_argument("--external", type=Path, help="external observer CSV")
    parser.add_argument("--max-sample-gap-ms", type=int, default=2000)
    args = parser.parse_args()
    if not 100 <= args.max_sample_gap_ms <= 60000:
        parser.error("invalid maximum sample gap")
    try:
        segments, errors, digest = read_telemetry(args.telemetry)
        result = {"schema": 1, "telemetry_sha256": digest,
                  "segments": [analyze_segment(segment) for segment in segments],
                  "parse_errors": errors, "qualification": "not-proven",
                  "limitations": [
                      "Telemetry may be truncated, interleaved or missing due to ring rotation.",
                      "Internal outage estimates are not client-observed downtime.",
                      "External sample timestamps have a separate clock; no automatic alignment.",
                      "A span between down samples does not prove continuous outage; the upper interval assumes one uninterrupted outage."
                  ]}
        if args.external:
            result["external"] = read_external(args.external, args.max_sample_gap_ms)
        print(json.dumps(result, indent=2))
        return 0 if segments and not errors else 1
    except (OSError, ValueError, KeyError, InvalidOperation) as exc:
        print(f"telemetry analysis incomplete: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
