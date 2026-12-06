#!/usr/bin/env python3
"""Validate a complete operator-collected RTL8367S VLAN inventory.
Never returns a production qualification token or claims traffic isolation.
"""
import argparse
import hashlib
import json
import re
from pathlib import Path

HEADER = "vid\tmembers_hex\tuntag_hex"
KNOWN = 0x3001f
ACCESS = 0x1c
ROW = re.compile(r"([1-9][0-9]*)\t([0-9a-fA-F]{1,8})\t([0-9a-fA-F]{1,8})")

def analyze(data):
    rows = data.decode("ascii").splitlines()
    if len(rows) != 4095 or rows[0] != HEADER:
        raise ValueError("expected header and exactly 4094 VLAN records")
    populated, shared, unexpected = [], [], []
    for vid, row in enumerate(rows[1:], 1):
        match = ROW.fullmatch(row)
        if not match or int(match[1]) != vid:
            raise ValueError(f"invalid or missing sequential VID {vid}")
        m, u = int(match[2], 16), int(match[3], 16)
        if u & ~m:
            raise ValueError(f"untag outside membership at VID {vid}")
        if m:
            entry = {"vid": vid, "members_hex": f"0x{m:x}", "untag_hex": f"0x{u:x}"}
            populated.append(entry)
            if m & 1 and m & ACCESS:
                shared.append(vid)
            if m & ~KNOWN:
                unexpected.append(vid)
    return {
        "sha256": hashlib.sha256(data).hexdigest(),
        "inventory_complete": True,
        "atomic_snapshot": False,
        "vlan_count": 4094,
        "populated": populated,
        "empty_count": 4094-len(populated),
        "wan_access_shared_vids": shared,
        "unexpected_port_bits_vids": unexpected,
        "qualification": "INCOMPLETE",
        "traffic_isolation_proven": False,
    }

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("inventory", type=Path)
    args = p.parse_args()
    try:
        report = analyze(args.inventory.read_bytes())
    except (OSError, ValueError) as exc:
        p.exit(1, f"invalid inventory: {exc}\n")
    print(json.dumps(report, indent=2))

if __name__ == "__main__":
    main()
