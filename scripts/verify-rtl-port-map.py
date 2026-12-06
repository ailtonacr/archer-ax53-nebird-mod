#!/usr/bin/env python3
"""Interpret paired read-only observations against the documented SDK map.

Matching values are consistency evidence, not proof of the Linux mapping or
of physical traffic isolation. This verifier never authorizes a transition.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

MAP = {0: 0, 1: 1, 2: 2, 3: 3, 4: 4, 16: 6, 17: 7}
HEADER = 'ax53-port-crosscheck-v1'


def analyze(data):
    lines = data.decode('ascii').splitlines()
    if not lines or lines[0] != HEADER or len(lines) != 10:
        raise ValueError('expected one complete, repeat-matched sample')
    ports, regs = {}, {}
    for line in lines[1:]:
        p = re.fullmatch(r'ptype\t(0|1|2|3|4|16|17)\t([012])', line)
        r = re.fullmatch(r'reg\t(07a9|07aa)\t([0-9a-f]{1,4})', line)
        if p:
            port, value = map(int, p.groups())
            if port in ports:
                raise ValueError('duplicate port')
            ports[port] = value
        elif r:
            address, value = r.groups()
            if address in regs:
                raise ValueError('duplicate register')
            regs[address] = int(value, 16)
        else:
            raise ValueError('invalid sample row')
    if ports.keys() != MAP.keys() or regs.keys() != {'07a9', '07aa'}:
        raise ValueError('incomplete sample')
    ingress, accept = regs['07a9'], regs['07aa']
    if ingress & ~0x7ff:
        raise ValueError('unexpected ingress bits outside SDK mask')
    rows = []
    for logical, physical in MAP.items():
        raw = (accept >> (2 * physical)) & 3
        rows.append({'logical_port': logical, 'sdk_physical_port': physical,
                     'ptype': ports[logical], 'sdk_accept': raw,
                     'sdk_ingress_enabled': bool(ingress & (1 << physical)),
                     'consistent': raw == ports[logical]})
    return {'sample_sha256': hashlib.sha256(data).hexdigest(),
            'ingress_raw': f'0x{ingress:04x}', 'accept_raw': f'0x{accept:04x}',
            'ports': rows, 'sdk_mapping_consistent': all(r['consistent'] for r in rows),
            'linux_mapping_independently_proven': False,
            'traffic_isolation_proven': False, 'qualification': 'INCOMPLETE'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('sample', type=Path)
    args = parser.parse_args()
    try:
        result = analyze(args.sample.read_bytes())
    except (OSError, ValueError) as exc:
        print(f'INVALID PORT SAMPLE: {exc}', file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2))
    return 0 if result['sdk_mapping_consistent'] else 2


if __name__ == '__main__':
    sys.exit(main())
