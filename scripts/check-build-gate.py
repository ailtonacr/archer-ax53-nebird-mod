#!/usr/bin/env python3
"""Fail closed unless the entire pre-firmware implementation tracker is complete."""
import argparse
import re
import sys
from pathlib import Path

REQUIRED = {f"A{i:02}" for i in range(1, 29)} | {f"B{i:02}" for i in range(1, 7)}
STATUSES = {"Pendente", "Parcial", "Concluído"}

def blockers(document):
    found = {}
    for line in document.splitlines():
        if not line.startswith("|"):
            continue
        fields = [part.strip() for part in line.split("|")[1:-1]]
        if not fields or not re.fullmatch(r"[AB][0-9]+", fields[0]):
            continue
        ident = fields[0]
        if len(fields) != 4 or ident in found or fields[1] not in STATUSES or not fields[2] or not fields[3]:
            raise ValueError(f"invalid or duplicate checklist row: {ident}")
        found[ident] = fields[1]
    missing = REQUIRED - found.keys()
    if missing:
        raise ValueError("missing checklist IDs: " + ", ".join(sorted(missing)))
    return sorted((ident, status) for ident, status in found.items() if status != "Concluído")

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("checklist", type=Path)
    args = p.parse_args()
    try:
        pending = blockers(args.checklist.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"BUILD BLOCKED: {exc}", file=sys.stderr)
        return 1
    if pending:
        print("BUILD BLOCKED: " + ", ".join(f"{i}={s}" for i, s in pending), file=sys.stderr)
        return 1
    print("Checklist A/B complete; remaining build safeguards still apply.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
