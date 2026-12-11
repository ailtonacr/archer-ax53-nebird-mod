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
import tarfile

HERE = Path(__file__).resolve().parent
BRANCH = "feat/managed-switch-router-on-a-stick"
STOCK = "5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf"
FIRMWARE = "output/Archer-AX53-Failover-final.bin"
REQUIRED_NATIVE = {
    "usr/sbin/xtables-multi", "usr/sbin/dnsmasq", "usr/sbin/ip",
    "usr/sbin/conntrack", "sbin/netifd", "bin/busybox", "usr/bin/flock",
    "lib/modules/4.4.60/ecm.ko",
    "lib/modules/4.4.60/qca-ssdk.ko",
    "usr/bin/ledcli", "usr/bin/switch_led", "etc/init.d/switch_led",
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


def load_module(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_context():
    return load_module("release_context", "build-context.py")


candidate = load_module("release_candidate", "verify-native-candidate.py")


def verify_frozen_build_gate(archive):
    """Recheck the original checklist, not the post-build source tree."""
    gate = load_module("release_gate", "check-build-gate.py")
    with tarfile.open(archive, "r:") as source:
        matches = [member for member in source if member.name == "CHECKLIST.md"]
        require(len(matches) == 1 and matches[0].isfile() and
                0 < matches[0].size <= 2 * 1024 * 1024,
                "missing or invalid frozen checklist")
        with source.extractfile(matches[0]) as stream:
            checklist = stream.read().decode("utf-8")
    pending = gate.blockers(checklist, "build")
    require(not pending, "frozen build gate closed: " + ", ".join(
        ident for ident, _ in pending))
    return True


def verify_archive_runtime(archive, runtime_hashes):
    """Check all byte-for-byte packaged sources, without extracting or executing."""
    with tarfile.open(archive, "r:") as source:
        members = {}
        for member in source:
            require(member.name not in members, "duplicate source archive member")
            members[member.name] = member

        def member_stream(name):
            member = members.get(name)
            require(member is not None and member.isfile(),
                    f"missing regular frozen runtime source: {name}")
            return source.extractfile(member)

        with member_stream("mods/020-managed-switch.sh") as stream:
            raw = stream.read(1024 * 1024 + 1)
        require(len(raw) <= 1024 * 1024, "oversized packaging source")
        mapping = candidate.runtime_source_map(raw.decode("utf-8"))
        for image_path, source_path in sorted(mapping.items()):
            require(image_path in runtime_hashes,
                    f"missing packaged runtime evidence: {image_path}")
            h = hashlib.sha256()
            with member_stream(source_path) as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    h.update(chunk)
            require(h.hexdigest() == runtime_hashes[image_path],
                    f"packaged runtime differs from frozen source: {image_path}")
    return len(mapping)


def hashes(value, required):
    require(isinstance(value, dict) and required <= set(value), "incomplete hash inventory")
    for name, sha in value.items():
        require(isinstance(name, str) and not name.startswith("/") and
                ".." not in Path(name).parts and isinstance(sha, str) and HEX.fullmatch(sha),
                "invalid hash inventory entry")


def verify_image_evidence(receipt, context, image_hash, size, number):
    require(isinstance(receipt, dict) and set(receipt) == {
        "schema_version", "build_number", "inputs", "image_sha256", "image_bytes",
        "geometry", "native_sha256", "runtime_sha256", "qualification", "context_sha256",
        "installation_authorized",
    }, "unexpected independent verification fields")
    require(type(receipt["schema_version"]) is int and receipt["schema_version"] == 2,
            "unsupported evidence schema")
    require(type(receipt["build_number"]) is int and receipt["build_number"] == number,
            "independent verification build mismatch")
    require(receipt["inputs"] == context["inputs"], "verification belongs to different frozen inputs")
    require(receipt["context_sha256"] == candidate.context_digest(context),
            "verification belongs to different frozen context")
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
    for rel, expected in candidate.STOCK_MODULES.items():
        require(receipt["native_sha256"][rel] == expected,
                f"qualified stock module evidence differs: {rel}")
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
    require(regular(root, "output/build.exit").read_bytes() == b"0\n", "build did not complete")
    require(regular(root, "verification/verify.exit").read_bytes() == b"0\n",
            "independent verifier did not complete")
    image = regular(root, FIRMWARE)
    require(digest(image) == expected, "candidate image hash mismatch")
    evidence = regular(root, "verification/evidence/verification.json")
    receipt = read_json(evidence)
    verify_image_evidence(receipt, context, expected, image.stat().st_size, number)
    archive = regular(root, "inputs/source.tar")
    verify_frozen_build_gate(archive)
    archive_members = verify_archive_runtime(archive, receipt["runtime_sha256"])
    package = load_module("release_timeout", "package-timeout.py")
    package.verify(*(regular(root, "inputs/" + name) for name in
                     ("timeout_receipt", "timeout_binary", "timeout_source", "timeout_license", "timeout_report")))
    for rel, source in (("usr/bin/timeout", "timeout_binary"),
                        ("usr/share/licenses/ax53-timeout/receipt.json", "timeout_receipt"),
                        ("usr/share/licenses/ax53-timeout/COPYING", "timeout_license")):
        require(receipt["runtime_sha256"].get(rel) == digest(regular(root, "inputs/" + source)),
                f"qualified runtime input differs: {rel}")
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
            "verification_sha256": digest(evidence), "archive_runtime_members": archive_members,
            "installation_authorized": False}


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
