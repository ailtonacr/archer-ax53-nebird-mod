#!/usr/bin/env python3
"""Read-only checks of the frozen Build18 image and independent evidence.

This does not authorize installation, invoke SSH or modify any device.
The caller still needs the engineering gate and attended recovery procedure.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import stat
import sys

HERE = Path(__file__).resolve().parent
BRANCH = "feat/managed-switch-router-on-a-stick"
STOCK = "5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf"
FIRMWARE = "output/Archer-AX53-Failover-final.bin"
REQUIRED_NATIVE = {
    "usr/sbin/xtables-multi", "usr/sbin/dnsmasq", "usr/sbin/ip",
    "usr/sbin/conntrack", "sbin/netifd", "bin/busybox", "usr/bin/flock",
    "lib/modules/4.4.60/ecm.ko",
    "lib/modules/4.4.60/qca-ssdk.ko",
}
REQUIRED_RUNTIME = {
    "etc/init.d/ax53-control-recovery",
    "etc/hotplug.d/switch/99-managed-switch",
    "usr/lib/managed-switch/rtl-readback",
    "www/webpages/js/ManagedSwitchPage-AX.js.gz",
    "www/webpages/js/index-D26yCMJF.js.gz",
    "usr/sbin/ax53-failover",
    "usr/lib/gateway-failover/offload-policy.sh",
    "usr/lib/gateway-failover/offload-ecm.sh",
    "usr/lib/gateway-failover/platform-l3.sh",
    "usr/lib/gateway-failover/board-qualification",
    "usr/lib/gateway-failover/qualified-platform",
    "usr/lib/gateway-failover/gf-health",
    "usr/lib/gateway-failover/wan-dhcp.script",
}
HEX = re.compile(r"[0-9a-f]{64}")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def regular(root, rel):
    path = root / rel
    for parent in path.parents:
        if parent == root:
            break
        require(stat.S_ISDIR(parent.lstat().st_mode), f"invalid parent for {rel}")
    require(stat.S_ISREG(path.lstat().st_mode), f"invalid evidence file {rel}")
    return path


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def unique(pairs):
    value = {}
    for key, item in pairs:
        require(key not in value, "duplicate JSON field")
        value[key] = item
    return value


def read_json(path):
    require(path.stat().st_size <= 4 * 1024 * 1024, "oversized evidence")
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def load_context():
    spec = importlib.util.spec_from_file_location("release_context", HERE / "build-context.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def hashes(value, required):
    require(isinstance(value, dict) and required <= set(value), "incomplete hash inventory")
    for name, sha in value.items():
        require(isinstance(name, str) and not name.startswith("/") and
                ".." not in Path(name).parts and isinstance(sha, str) and HEX.fullmatch(sha),
                "invalid hash inventory entry")


def verify_image_evidence(receipt, context, image_hash, size, number):
    require(isinstance(receipt, dict) and set(receipt) == {
        "schema_version", "build_number", "inputs", "image_sha256", "image_bytes",
        "geometry", "native_sha256", "runtime_sha256", "qualification",
        "installation_authorized",
    }, "unexpected independent verification fields")
    require(type(receipt["schema_version"]) is int and receipt["schema_version"] == 1,
            "unsupported evidence schema")
    require(type(receipt["build_number"]) is int and receipt["build_number"] == number,
            "independent verification build mismatch")
    require(receipt["inputs"] == context["inputs"], "verification belongs to different frozen inputs")
    require(receipt["image_sha256"] == image_hash and type(receipt["image_bytes"]) is int
            and receipt["image_bytes"] == size, "independent verification image mismatch")
    require(receipt["qualification"] == "image-only" and receipt["installation_authorized"] is False,
            "image evidence must not claim installation authorization")
    geometry = receipt["geometry"]
    require(isinstance(geometry, dict) and set(geometry) == {
        "LEB_SIZE", "KERNEL_PEBS", "ROOTFS_PEBS", "PARTITION_SIZE_BYTES",
        "ubi_bytes", "kernel_sha256",
    }, "invalid geometry receipt")
    for key in ("LEB_SIZE", "KERNEL_PEBS", "ROOTFS_PEBS", "PARTITION_SIZE_BYTES", "ubi_bytes"):
        require(type(geometry[key]) is int and geometry[key] > 0, "invalid image geometry")
    require(geometry["ubi_bytes"] <= geometry["PARTITION_SIZE_BYTES"]
            and HEX.fullmatch(geometry["kernel_sha256"]), "invalid partition budget or kernel hash")
    hashes(receipt["native_sha256"], REQUIRED_NATIVE)
    hashes(receipt["runtime_sha256"], REQUIRED_RUNTIME)


def verify(root, expected):
    require(isinstance(expected, str) and HEX.fullmatch(expected), "explicit image SHA256 required")
    root = root.resolve(strict=True)
    context = read_json(regular(root, "inputs/context.json"))
    inputs = context["inputs"]
    number = inputs["build_number"]
    require(type(number) is int and number >= 18 and inputs["branch"] == BRANCH
            and inputs["stock_sha256"] == STOCK, "unexpected frozen release identity")
    module = load_context()
    expected_metadata = module.metadata(
        context, regular(root, "inputs/source.tar"), regular(root, "inputs/stock"),
        regular(root, "inputs/public_key"), inputs["toolchain_image_id"], number,
        regular(root, "inputs/timeout_receipt"),
    )
    require(regular(root, "output/build.exit").read_text().strip() == "0", "build did not complete")
    image = regular(root, FIRMWARE)
    require(digest(image) == expected, "candidate image hash mismatch")
    evidence = regular(root, "verification/evidence/verification.json")
    verify_image_evidence(read_json(evidence), context, expected, image.stat().st_size, number)
    meta = regular(root, "source/rootfs/etc/managed-switch-build")
    pairs = {}
    for line in meta.read_text().splitlines():
        key, sep, value = line.partition("=")
        require(sep and key not in pairs, "invalid generated build metadata")
        pairs[key] = value
    for key, value in {"build": str(number), **expected_metadata}.items():
        require(pairs.get(key) == value, f"generated metadata differs: {key}")
    require(digest(image) == expected, "image changed during check")
    return {"build": number, "commit": inputs["commit"], "image_sha256": expected,
            "verification_sha256": digest(evidence), "installation_authorized": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_dir", type=Path)
    parser.add_argument("expected_sha256")
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.build_dir, args.expected_sha256), sort_keys=True))
    except (OSError, ValueError, TypeError, KeyError) as exc:
        print(f"RELEASE EVIDENCE BLOCKED: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
