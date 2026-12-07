#!/usr/bin/env python3
"""Validate phase-specific gates for a candidate, isolated installation or production."""
import argparse
import re
import sys
from pathlib import Path

REQUIRED = {f"A{i:02}" for i in range(1, 29)} | {f"B{i:02}" for i in range(1, 7)}
STATUSES = {"Pendente", "Parcial", "Concluído"}
# Operator-approved separation of candidate generation and physical qualification.
# A deferred item keeps its real status; it is NOT considered passed.
LAB_QUALIFICATION = {"A07", "A10", "A11", "A12", "A13", "A15", "A17", "B04"}
FREEZE_IN_BUILD = {"A28", "B06"}
BUILD_DEFERRED = LAB_QUALIFICATION | FREEZE_IN_BUILD | {"B03"}
IMAGE_REQUIRED = {"C01", "C02"}
PRODUCTION_REQUIRED = IMAGE_REQUIRED | {f"D{i:02}" for i in range(1, 8)}
PHASES = ("build", "install", "production")

def blockers(document, phase="build"):
    if phase not in PHASES:
        raise ValueError("unknown gate phase")
    found = {}
    for line in document.splitlines():
        if not line.startswith("|"):
            continue
        fields = [part.strip() for part in line.split("|")[1:-1]]
        if not fields or not re.fullmatch(r"[ABCD][0-9]+", fields[0]):
            continue
        ident = fields[0]
        if len(fields) != 4 or ident in found or fields[1] not in STATUSES or not fields[2] or not fields[3]:
            raise ValueError(f"invalid or duplicate checklist row: {ident}")
        found[ident] = fields[1]
    required = REQUIRED | (IMAGE_REQUIRED if phase == "install" else
                           PRODUCTION_REQUIRED if phase == "production" else set())
    missing = required - found.keys()
    if missing:
        raise ValueError("missing checklist IDs: " + ", ".join(sorted(missing)))
    # Only explicitly assigned IDs may be deferred; new A/B rows block by default.
    deferred = BUILD_DEFERRED if phase == "build" else LAB_QUALIFICATION if phase == "install" else set()
    return sorted((ident, status) for ident, status in found.items()
                  if status != "Concluído" and ident not in deferred
                  and (phase == "production" or ident[0] in "AB" or
                       (phase == "install" and ident[0] == "C")))

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("checklist", type=Path)
    p.add_argument("--phase", choices=PHASES, default="build")
    args = p.parse_args()
    try:
        pending = blockers(args.checklist.read_text(encoding="utf-8"), args.phase)
    except (OSError, ValueError) as exc:
        print(f"{args.phase.upper()} BLOCKED: {exc}", file=sys.stderr)
        return 1
    if pending:
        print(args.phase.upper() + " BLOCKED: " + ", ".join(f"{i}={s}" for i, s in pending), file=sys.stderr)
        return 1
    print(args.phase.upper() + " checklist gate passed.")
    if args.phase == "build":
        print("Candidate only: frozen input verification is mandatory; physical qualification and installation remain separate.")
    elif args.phase == "install":
        print("Isolated lab installation only; independent recovery and operator authorization still required.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
