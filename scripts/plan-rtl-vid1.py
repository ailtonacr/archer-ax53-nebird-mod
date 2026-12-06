#!/usr/bin/env python3
"""Offline VID1 migration proposal from a complete observed raw snapshot.
No device access, command execution or qualification receipt.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

PORTS = (0, 1, 2, 3, 4, 16, 17)
MASK = 0x3001f


def parse(raw):
    rows = raw.decode("ascii").splitlines()
    if len(rows) != 4104 or rows[0] != "vid\tmembers_hex\tuntag_hex":
        raise ValueError("complete raw snapshot required")
    vlans, ports = {}, {}
    for vid, line in enumerate(rows[1:4095], 1):
        f = line.split("\t")
        if len(f) != 3 or f[0] != str(vid) or not all(re.fullmatch("[0-9a-fA-F]{1,8}", x) for x in f[1:]):
            raise ValueError("invalid VID row")
        m,u = (int(x,16) for x in f[1:])
        if m & ~MASK or u & ~m:
            raise ValueError("invalid membership")
        vlans[vid] = [m,u]
    for port, line in zip(PORTS, rows[4095:4102]):
        f = line.split("\t")
        if len(f)!=5 or f[:2]!=["port",str(port)] or not all(re.fullmatch("0|[1-9][0-9]*", x) for x in f[2:]):
            raise ValueError("invalid port row")
        p, pri, typ = map(int,f[2:])
        if not (1<=p<=4094 and 0<=pri<=7 and 0<=typ<=2):
            raise ValueError("invalid port settings")
        ports[port]=[p,pri,typ]
    regs={}
    for name,line in zip(("ingress","accept"),rows[4102:]):
        f=line.split("\t")
        if len(f)!=2 or f[0]!=name or not re.fullmatch("0|[1-9][0-9]*",f[1]) or int(f[1])>65535:
            raise ValueError("invalid register")
        regs[name]=int(f[1])
    for p in PORTS:
        physical=p if p<16 else p-10
        if (regs["accept"]>>(2*physical))&3 != ports[p][2]:
            raise ValueError("accept register disagrees with port getter")
    return vlans, ports, regs


def plan(raw, control):
    if not 3<=control<=4093:
        raise ValueError("invalid control VID")
    vlans,ports,regs=parse(raw)
    # Only the exact previously observed stock-managed baseline is supported.
    # A different VLAN or profile requires separate operator investigation.
    if {v: x for v,x in vlans.items() if x!=[0,0]} != {1:[0x3001f,0x3001f],2:[0x1001e,0x1c],4094:[3,1]}:
        raise ValueError("unknown baseline or existing control VLAN")
    expected={0:[4094,0,0],1:[2,0,0],2:[2,0,0],3:[2,0,0],4:[2,0,0],16:[1,0,1],17:[1,0,0]}
    if ports!=expected or regs!={"ingress":223,"accept":4096}:
        raise ValueError("unexpected PVID, priority or ingress baseline")
    # CPU16 PVID is irrelevant while tagged-only, but leave stock PVID
    # unchanged. VID1 has no forwarding membership in the target.
    # No raw register writes or undocumented deletion commands emitted.
    changes=[
        {"object":"vlan:1","before":vlans[1],"after":[0,0]},
        {"object":"port:1:accept","before":ports[1][2],"after":1},
        {"object":f"vlan:{control}","before":[0,0],"after":[65538,0]},
    ]
    return {
        "schema":"AX53-VID1-LAB-PLAN-V1",
        "qualification":"INCOMPLETE",
        "source_sha256":hashlib.sha256(raw).hexdigest(),
        "control_vid_candidate":control,
        "requirements":["independent recovery and isolated lab","confirm control VID reservation","verify effective setter ABI and CPU mapping","test tagged and untagged traffic with positive controls","verify rollback and reboot"],
        "target_changes":changes,
        "rollback_targets":[{"object":c["object"],"before":c["after"],"after":c["before"]} for c in reversed(changes)],
        "unchanged":{"vlan:2":vlans[2],"vlan:4094":vlans[4094],"port_pvids":{str(p):ports[p][0] for p in PORTS}},
        "execution":"NOT_AUTHORIZED: target states only; order and setter semantics require physical qualification",
    }


def verify_round_trip(raw, control, target_raw, rollback_raw):
    """Compare exact complete captures; never infer physical isolation."""
    proposal = plan(raw, control)
    baseline = parse(raw)
    target = parse(target_raw)
    rollback = parse(rollback_raw)
    expected_vlans = {vid: value[:] for vid, value in baseline[0].items()}
    expected_ports = {port: value[:] for port, value in baseline[1].items()}
    expected_regs = baseline[2].copy()
    for change in proposal["target_changes"]:
        kind, index, *field = change["object"].split(":")
        index = int(index)
        if kind == "vlan" and not field:
            expected_vlans[index] = change["after"]
        elif kind == "port" and field == ["accept"]:
            expected_ports[index][2] = change["after"]
            physical = index if index < 16 else index - 10
            shift = 2 * physical
            expected_regs["accept"] = (
                (expected_regs["accept"] & ~(3 << shift))
                | (change["after"] << shift)
            )
        else:
            raise ValueError("unsupported proposal target")

    def require_equal(label, actual, expected):
        different = []
        for category, a, e in zip(("vlan", "port", "register"), actual, expected):
            different.extend(f"{category}:{k}" for k in e if a[k] != e[k])
        if different:
            raise ValueError(
                f"{label} snapshot mismatch ({len(different)} objects): "
                + ", ".join(different[:12])
            )

    require_equal("target", target, (expected_vlans, expected_ports, expected_regs))
    require_equal("rollback", rollback, baseline)
    return {
        "schema": "AX53-VID1-ROUND-TRIP-EVIDENCE-V1",
        "qualification": "INCOMPLETE",
        "control_vid_candidate": control,
        "source_sha256": proposal["source_sha256"],
        "target_sha256": hashlib.sha256(target_raw).hexdigest(),
        "rollback_sha256": hashlib.sha256(rollback_raw).hexdigest(),
        "comparison": "EXACT_TARGET_AND_ROLLBACK_READBACK",
        "checked_each_capture": {"vlans": 4094, "ports": 7, "registers": 2},
        "remaining_requirements": proposal["requirements"],
        "limitations": [
            "Snapshots are temporally distributed, not an atomic hardware view",
            "Capture origin, writer exclusion, setter order, traffic isolation and reboot must be independently qualified",
            "Not a commissioning receipt and does not authorize any mutation",
        ],
    }


def read_snapshot(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 200000:
        raise ValueError("invalid snapshot file")
    return path.read_bytes()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot",type=Path)
    parser.add_argument("--control-vid",type=int,required=True)
    parser.add_argument("--target-snapshot", type=Path)
    parser.add_argument("--rollback-snapshot", type=Path)
    a=parser.parse_args()
    try:
        if bool(a.target_snapshot) != bool(a.rollback_snapshot):
            raise ValueError("target and rollback snapshots are both required")
        raw = read_snapshot(a.snapshot)
        if a.target_snapshot:
            result = verify_round_trip(raw, a.control_vid,
                                       read_snapshot(a.target_snapshot),
                                       read_snapshot(a.rollback_snapshot))
        else:
            result = plan(raw, a.control_vid)
        print(json.dumps(result,indent=2,sort_keys=True))
    except (ValueError, OSError, UnicodeError) as exc:
        print(f"VID1 plan refused: {exc}",file=sys.stderr)
        return 1
    return 0


if __name__=="__main__":
    sys.exit(main())
