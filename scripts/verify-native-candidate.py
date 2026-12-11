#!/usr/bin/env python3
"""Independent verification of frozen AX53 candidate images, without flashing.

Run in the recorded offline toolchain with frozen inputs and candidate mounted
read-only. Uses the existing UBI extractor and build-context implementation.
The resulting evidence is image verification, not physical qualification.
"""
import argparse
import gzip
import hashlib
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys

HERE = Path(__file__).resolve().parent
FIRMWARE = "Archer-AX53-Failover-final.bin"
STOCK_SHA = "5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf"
RUNTIME = "usr/lib/gateway-failover"
MOD = "mods/020-managed-switch-files"
NATIVE = (
    "usr/sbin/xtables-multi", "usr/sbin/dnsmasq", "usr/sbin/ip",
    "usr/sbin/conntrack", "sbin/netifd", "bin/busybox", "usr/bin/flock",
    "lib/modules/4.4.60/ecm.ko", "lib/modules/4.4.60/qca-ssdk.ko",
    "usr/bin/ledcli", "usr/bin/switch_led",
)
NATIVE_LINKS = {
    "sbin/udhcpc": "../bin/busybox",
    "usr/sbin/iptables": "xtables-multi",
    "usr/sbin/iptables-restore": "xtables-multi",
}
BOOT_LINKS = {
    "etc/rc.d/S99zzgateway-failover": "../init.d/gateway-failover",
    "etc/rc.d/K04gateway-failover": "../init.d/gateway-failover",
    "etc/rc.d/S99managed-switch": "../init.d/managed-switch",
    "etc/rc.d/S20ax53-control-recovery": "../init.d/ax53-control-recovery",
}
STOCK_MODULES = {
    "lib/modules/4.4.60/ecm.ko": "92fb905d00b98b60e4797bf5b80a6c3b42bc0036b83868b2117c5ab01079db52",
    "lib/modules/4.4.60/qca-ssdk.ko": "f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428",
}
GENERATED = {
    f"{RUNTIME}/rtl-full-diagnostic": "scripts/collect-rtl-vlan-batch.sh",
    f"{RUNTIME}/rtl-vlan-batch.awk": "scripts/rtl-vlan-batch.awk",
    f"{RUNTIME}/rtl-snapshot.awk": "scripts/rtl-snapshot.awk",
}
GUARDED = (
    "sbin/portspeed", "etc/hotplug.d/iface/65-iptv",
    "etc/hotplug.d/switch/65-iptv", "etc/hotplug.d/iface/08-switch_lut",
    "lib/switch/core_phy.sh",
)
EXECUTABLE = {
    "usr/sbin/ax53-failover", "usr/sbin/ax53-switch",
    "etc/init.d/gateway-failover", "etc/init.d/managed-switch",
    "etc/init.d/ax53-control-recovery", "etc/hotplug.d/switch/99-managed-switch",
    "usr/lib/managed-switch/rtl-readback", f"{RUNTIME}/board-adapter",
    f"{RUNTIME}/board-qualification", f"{RUNTIME}/qualified-platform",
    f"{RUNTIME}/gf-health", f"{RUNTIME}/wan-dhcp.script",
    f"{RUNTIME}/rtl-full-diagnostic", f"{RUNTIME}/rtl-ownership",
    f"{RUNTIME}/rtl-readback", f"{RUNTIME}/rtl-getter-probe",
    f"{RUNTIME}/led-shim/ledcli",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def regular(root, rel):
    rel = PurePosixPath(rel)
    require(not rel.is_absolute() and rel.parts and ".." not in rel.parts,
            f"invalid relative path {rel}")
    path = root.joinpath(*rel.parts)
    for parent in path.parents:
        if parent == root:
            break
        require(stat.S_ISDIR(parent.lstat().st_mode), f"non-directory parent: {rel}")
    require(stat.S_ISREG(path.lstat().st_mode), f"not a regular file: {rel}")
    return path


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def same(left, right, label):
    digest = sha(left)
    require(left.stat().st_size == right.stat().st_size and digest == sha(right),
            f"bytes differ: {label}")
    return digest


def absent(root, rel):
    path = root / rel
    require(not path.exists() and not path.is_symlink(), f"unexpected file: {rel}")


def parse_pairs(path, comments=False):
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if comments and (not line.strip() or line.lstrip().startswith("#")):
            continue
        key, sep, value = line.partition("=")
        require(sep and re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_]*", key)
                and key not in result, f"invalid metadata: {path.name}")
        result[key] = value
    return result


def exact_fields(actual, expected, label):
    for key, value in expected.items():
        require(actual.get(key) == str(value), f"{label}: mismatch for {key}")


def unpack(preparer, archive, binary, target, log):
    target.mkdir(mode=0o700)
    preparer.extract_source(archive, target)
    # Do not permit ambient layout overrides or Python module injection.
    env = {key: value for key, value in os.environ.items()
           if key not in {"PYTHONPATH", "UBIREADER_SRC_OVERRIDE", "BASH_ENV"}
           and not key.endswith("_OVERRIDE")}
    with log.open("xb") as output:
        subprocess.run(["bash", str(target / "01-unpack-ubi.sh"), str(binary)],
                       cwd=target, env=env, stdout=output, stderr=subprocess.STDOUT,
                       check=True, timeout=600)
    root = target / "rootfs"
    require(stat.S_ISDIR(root.lstat().st_mode), "extracted rootfs missing")
    return root


def layout(workspace):
    data = parse_pairs(regular(workspace, "tmp-ubi/ubi_layout.env"), comments=True)
    result = {}
    for key in ("LEB_SIZE", "KERNEL_PEBS", "ROOTFS_PEBS", "PARTITION_SIZE_BYTES"):
        value = data.get(key, "")
        require(re.fullmatch(r"[0-9]+", value) and int(value) > 0,
                f"invalid UBI geometry: {key}")
        result[key] = int(value)
    size = regular(workspace, "tmp-ubi/stock_ubi_size.txt").read_text().strip()
    require(re.fullmatch(r"[0-9]+", size), "invalid UBI size")
    result["ubi_bytes"] = int(size)
    require(0 < result["ubi_bytes"] <= result["PARTITION_SIZE_BYTES"],
            "UBI exceeds partition")
    return result


def kernel(workspace):
    candidates = list((workspace / "tmp-ubi").rglob("*kernel.ubifs"))
    require(len(candidates) == 1, "ambiguous extracted kernel")
    return regular(workspace, candidates[0].relative_to(workspace).as_posix())


def verify_geometry(image, stock, firmware):
    observed = layout(image)
    reference = layout(stock)
    for key in ("LEB_SIZE", "KERNEL_PEBS", "PARTITION_SIZE_BYTES"):
        require(observed[key] == reference[key], f"changed stock geometry: {key}")
    require(observed["ROOTFS_PEBS"] <= reference["ROOTFS_PEBS"],
            "rootfs reservation exceeds stock")
    with firmware.open("rb") as stream:
        stream.seek(28)
        require(stream.read(2) == b"\x50\x72", "unexpected firmware header")
    observed["kernel_sha256"] = same(kernel(image), kernel(stock), "stock kernel")
    return observed


def verify_links(root, links):
    for rel, target in links.items():
        path = root / rel
        for parent in path.parents:
            if parent == root:
                break
            require(stat.S_ISDIR(parent.lstat().st_mode), f"invalid link parent: {rel}")
        require(path.is_symlink() and os.readlink(path) == target, f"bad symbolic link: {rel}")
        # Check the expected relative target inside the extracted tree.
        resolved = (path.parent / target).resolve(strict=True)
        require(resolved.is_relative_to(root.resolve()) and stat.S_ISREG(resolved.stat().st_mode),
                f"link target outside image or not regular: {rel}")


def gzip_payload(path, limit):
    with gzip.open(path, "rb") as stream:
        value = stream.read(limit + 1)
    require(len(value) <= limit, f"decompressed payload too large: {path.name}")
    return value


def verify_spa(fw, source):
    module = "www/webpages/js/ManagedSwitchPage-AX.js.gz"
    bundle = "www/webpages/js/index-D26yCMJF.js.gz"
    expected = regular(source, "src/web/ManagedSwitchPage-AX.js").read_text(encoding="utf-8").encode("utf-8")
    observed = gzip_payload(regular(fw, module), 2 * 1024 * 1024)
    require(observed == expected, "SPA module differs from frozen source")
    require(b"dhcp_state" in observed, "missing failover SPA integration")
    version = hashlib.sha256(expected).hexdigest()[:12]
    main = gzip_payload(regular(fw, bundle), 16 * 1024 * 1024)
    for token in (b"/*__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__*/",
                  b'name:"managedSwitch"', b'key:"managedSwitch"',
                  f"./ManagedSwitchPage-AX.js?v={version}".encode("ascii")):
        require(main.count(token) == 1, "missing or ambiguous native SPA route")
    require(b"/webpages/managed-switch.html" not in main, "legacy standalone page reference")
    return {module: sha(regular(fw, module)), bundle: sha(regular(fw, bundle))}


def verify_native_led_service(fw, stock):
    """Only the private PATH wrapper may differ from the stock daemon."""
    rel = "etc/init.d/switch_led"
    original = regular(stock, rel).read_bytes()
    old = b"\tservice_start /usr/bin/switch_led"
    new = (b"\t(export PATH=/usr/lib/gateway-failover/led-shim:$PATH; "
           b"service_start /usr/bin/switch_led) # AX53_WAN_LED_BRIDGE")
    require(original.count(old) == 1, "unexpected stock LED service")
    observed = regular(fw, rel)
    require(observed.read_bytes() == original.replace(old, new),
            "stock LED service differs beyond private PATH integration")
    require(observed.stat().st_mode & 0o111, "LED service is not executable")
    return sha(observed)


def verify_native(fw, stock):
    verify_links(stock, NATIVE_LINKS)
    verify_links(fw, NATIVE_LINKS)
    hashes = {}
    for rel in NATIVE:
        hashes[rel] = same(regular(fw, rel), regular(stock, rel), rel)
        if rel in STOCK_MODULES:
            require(hashes[rel] == STOCK_MODULES[rel], f"wrong qualified stock module: {rel}")
    hashes["etc/init.d/switch_led"] = verify_native_led_service(fw, stock)
    # Preserve all regular stock kernel modules, not merely the selected ECM.
    reference = {p.relative_to(stock).as_posix() for p in (stock / "lib/modules").rglob("*.ko")
                 if p.is_file() and not p.is_symlink()}
    observed = {p.relative_to(fw).as_posix() for p in (fw / "lib/modules").rglob("*.ko")
                if p.is_file() and not p.is_symlink()}
    require(reference and reference == observed, "kernel module inventory changed")
    for rel in sorted(reference):
        hashes[rel] = same(regular(fw, rel), regular(stock, rel), rel)
    return hashes


def runtime_source_map(patch):
    """Return the explicit source-to-image mapping shared by both verifiers."""
    matches = re.findall(r"^for file in (board-adapter .*?); do$", patch, re.M)
    require(len(matches) == 1, "ambiguous runtime packaging allowlist")
    names = matches[0].split()
    require(len(names) == len(set(names)) and all(re.fullmatch(r"[\w.-]+", n) for n in names),
            "invalid runtime allowlist")
    files = {f"{RUNTIME}/{name}": f"{MOD}/{RUNTIME}/{name}" for name in names}
    files[f"{RUNTIME}/led-shim/ledcli"] = f"{MOD}/{RUNTIME}/led-shim/ledcli"
    files.update(GENERATED)
    for rel in ("usr/sbin/ax53-failover", "usr/sbin/ax53-switch",
                "etc/init.d/gateway-failover", "etc/init.d/managed-switch",
                "etc/init.d/ax53-control-recovery", "etc/hotplug.d/switch/99-managed-switch",
                "usr/lib/managed-switch/rtl-readback", "usr/lib/managed-switch/rtl-log.awk",
                "etc/gateway-failover/board.conf.example", "etc/gateway-failover/platform.conf.example",
                "etc/gateway-failover/default.conf", "etc/managed-switch/default.conf",
                "usr/lib/lua/luci/controller/admin/managed_switch.lua"):
        files[rel] = f"{MOD}/{rel}"
    return files


def audit_runtime_sources(source):
    """Check the frozen packaging/commissioning closure without executing shell."""
    mapping = runtime_source_map(regular(source, "mods/020-managed-switch.sh").read_text())
    package_members = {rel for rel in mapping if rel.startswith(RUNTIME + "/")}
    source_lib = source / MOD / RUNTIME
    actual = {f"{RUNTIME}/{path.relative_to(source_lib).as_posix()}"
              for path in source_lib.rglob("*") if not path.is_dir() or path.is_symlink()}
    expected = package_members - set(GENERATED)
    require(actual == expected,
            f"runtime source closure differs: missing={sorted(expected - actual)} "
            f"unpackaged={sorted(actual - expected)}")
    for rel in mapping.values():
        require(regular(source, rel).stat().st_size > 0, f"empty runtime source: {rel}")
    commission = regular(source, f"{MOD}/{RUNTIME}/commission-profile.sh").read_text()
    lists = re.findall(r"^    for name in (board-adapter .*?); do$", commission, re.M)
    require(len(lists) == 1, "ambiguous commissioning library allowlist")
    names = lists[0].split()
    require(len(names) == len(set(names)), "duplicate commissioning library member")
    commissioned = {f"{RUNTIME}/{name}" for name in names}
    require(commissioned == package_members,
            f"commissioning coverage differs: missing={sorted(package_members - commissioned)} "
            f"extra={sorted(commissioned - package_members)}")
    return mapping


def audit_dispatch_contract(source):
    """Check literal command closure at the documented dispatch boundaries.

    This is not a shell interpreter or a dynamic reachability proof.
    Indirect command variables are reviewed in NATIVE-FIRST-AUDIT.md.
    """
    def read(relative):
        return regular(source, relative).read_text(encoding="utf-8")

    def labels(body, indent):
        pattern = r"^" + " " * indent + r"([a-z][a-z0-9-]*(?:\|[a-z][a-z0-9-]*)*)\)"
        return {name for match in re.finditer(pattern, body, re.M)
                for name in match[1].split("|")}

    lib = f"{MOD}/{RUNTIME}"
    adapter = read(f"{lib}/board-adapter")
    platform = read(f"{lib}/qualified-platform")
    qualification = read(f"{lib}/board-qualification")
    transition = read(f"{lib}/transition.sh")
    cli = read(f"{MOD}/usr/sbin/ax53-failover")
    qual_body = qualification.split("bq_dispatch() {", 1)
    require(len(qual_body) == 2, "qualification dispatcher missing")
    qual_body = qual_body[1].split("\nif [", 1)[0]
    adapter_verbs = labels(adapter, 4)
    platform_verbs = labels(platform, 4)
    qualification_verbs = labels(qual_body, 8)
    cli_calls = set(re.findall(r"\bbounded_(?:monitor_)?adapter [0-9]+ ([a-z][a-z0-9-]+)", cli))
    steps = set(re.findall(r"\bgf_step [a-z0-9-]+ ([a-z][a-z0-9-]+)", transition))
    qual_calls = set(re.findall(r'"\$QUAL" ([a-z][a-z0-9-]+)', platform))
    for name, required, available in (
        ("CLI to adapter", cli_calls, adapter_verbs),
        ("adapter to platform", adapter_verbs - {"plan"}, platform_verbs),
        ("transition to platform", steps, platform_verbs),
        ("platform to qualification", qual_calls, qualification_verbs),
    ):
        require(required and not required - available,
                f"{name}: missing dispatch handlers {sorted(required - available)}")
    return {"cli_literal_calls": len(cli_calls), "adapter_verbs": len(adapter_verbs),
            "transition_steps": len(steps), "platform_verbs": len(platform_verbs),
            "qualification_literal_calls": len(qual_calls)}


def context_digest(context):
    canonical = json.dumps(context, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
    return hashlib.sha256(canonical.encode("ascii")).hexdigest()


def verify_runtime(fw, source, inputs, context, number, package):
    files = audit_runtime_sources(source)
    audit_dispatch_contract(source)
    actual = {p.relative_to(fw).as_posix() for p in (fw / RUNTIME).rglob("*")
              if not p.is_dir() or p.is_symlink()}
    require(actual == {rel for rel in files if rel.startswith(RUNTIME + "/")},
            "unexpected or missing runtime package members")
    hashes = {rel: same(regular(fw, rel), regular(source, src), rel)
              for rel, src in sorted(files.items())}
    for rel in EXECUTABLE:
        require(regular(fw, rel).stat().st_mode & 0o111, f"not executable: {rel}")
    for rel in ("etc/gateway-failover/board.conf", "etc/gateway-failover/control.key",
                f"{RUNTIME}/health-auth.sh", "www/webpages/managed-switch.html"):
        absent(fw, rel)
    exact_fields(parse_pairs(regular(fw, "etc/gateway-failover/default.conf"), comments=True),
                 {"mode": "disabled", "auto_return": 0, "interval": 1,
                  "fail_samples": 3, "recovery_samples": 30}, "failover defaults")
    exact_fields(parse_pairs(regular(fw, "etc/managed-switch/default.conf"), comments=True),
                 {"enabled": 0, "cpu_wan": 0}, "switch defaults")
    identity = parse_pairs(regular(fw, "etc/managed-switch-build"))
    receipt = context["inputs"]
    exact_fields(identity, {"build": number, "git_commit": receipt["commit"],
                            "git_tree": receipt["tree"], "git_branch": receipt["branch"],
                            "source_archive_sha256": receipt["source_archive_sha256"],
                            "stock_sha256": receipt["stock_sha256"],
                            "toolchain_image_id": receipt["toolchain_image_id"],
                            "timeout_receipt_sha256": context["timeout_receipt_sha256"]},
                 "firmware identity")
    health_manifest = regular(source, "openwrt/gateway-failover/gf-health.sha256")
    seen = set()
    for line in health_manifest.read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        require(match is not None, "invalid native health source manifest")
        digest, rel = match.groups()
        require(rel not in seen and sha(regular(source, rel)) == digest,
                "native health source/binary digest mismatch")
        seen.add(rel)
    require(seen == {"src/gf-health.c", f"{MOD}/{RUNTIME}/gf-health",
                     "openwrt/gateway-failover/gf-health-x86_64"},
            "incomplete native health manifest")
    init = regular(fw, "etc/inittab").read_text().splitlines()
    require(init.count("::respawn:/usr/sbin/ax53-failover supervise") == 1,
            "missing or duplicate stock init supervisor")
    for rel in GUARDED:
        require(re.search(r"ax53_vendor_|AX53", regular(fw, rel).read_text()),
                f"missing vendor guard: {rel}")
    verify_links(fw, BOOT_LINKS)
    for rel, src in (("usr/bin/timeout", "timeout_binary"),
                     ("usr/share/licenses/ax53-timeout/receipt.json", "timeout_receipt"),
                     ("usr/share/licenses/ax53-timeout/COPYING", "timeout_license"),
                     ("etc/dropbear/authorized_keys", "public_key")):
        value = same(regular(fw, rel), regular(inputs, src), rel)
        if src != "public_key":
            hashes[rel] = value
    package.validate_elf(regular(fw, "usr/bin/timeout"))
    package.validate_elf(regular(fw, f"{RUNTIME}/gf-health"))
    hashes.update(verify_spa(fw, source))
    return hashes


def run(args):
    inputs = args.inputs.resolve(strict=True)
    results = args.results.resolve(strict=True)
    root = args.output.absolute()
    require(not root.resolve().is_relative_to(inputs) and not root.resolve().is_relative_to(results),
            "output must be outside immutable inputs/results")
    context_module = load_module(HERE / "build-context.py", "candidate_context")
    preparer = load_module(HERE / "prepare-final-build.py", "candidate_preparer")
    context = context_module.load(regular(inputs, "context.json"))
    archive, stock = regular(inputs, "source.tar"), regular(inputs, "stock")
    number = args.build_number
    require(sha(stock) == STOCK_SHA, "stock does not match the qualified AX53 input")
    require(context["inputs"]["toolchain_image_id"] == args.image_id, "wrong toolchain ID")
    context_module.metadata(context, archive, stock, regular(inputs, "public_key"),
                            args.image_id, number, regular(inputs, "timeout_receipt"))
    preparer.package.verify(*(regular(inputs, name) for name in
                              ("timeout_receipt", "timeout_binary", "timeout_source",
                               "timeout_license", "timeout_report")))
    firmware = regular(results, FIRMWARE)
    require(firmware.stat().st_size > 30000000, "candidate image is too small")
    image_sha = sha(firmware)
    root.mkdir(mode=0o700, parents=False, exist_ok=False)
    source = root / "context"
    source.mkdir(mode=0o700)
    preparer.extract_source(archive, source)
    regular(source, "BUILD").write_text(f"{number}\n", encoding="ascii")
    context_module.verify_source(archive, source, number, exact=True)
    image, baseline = root / "image", root / "stock"
    fw_root = unpack(preparer, archive, firmware, image, root / "image.log")
    stock_root = unpack(preparer, archive, stock, baseline, root / "stock.log")
    evidence = {
        "schema_version": 2, "build_number": number, "inputs": context["inputs"],
        "context_sha256": context_digest(context),
        "image_sha256": image_sha, "image_bytes": firmware.stat().st_size,
        "geometry": verify_geometry(image, baseline, firmware),
        "native_sha256": verify_native(fw_root, stock_root),
        "runtime_sha256": verify_runtime(fw_root, source, inputs, context, number, preparer.package),
        "qualification": "image-only", "installation_authorized": False,
    }
    require(sha(firmware) == image_sha and sha(stock) == STOCK_SHA,
            "input changed during verification")
    with (root / "verification.json").open("x", encoding="utf-8") as stream:
        json.dump(evidence, stream, indent=2, sort_keys=True)
        stream.write("\n")
    print("NATIVE_CANDIDATE_IMAGE_VERIFIED", image_sha)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("inputs", "results", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--image-id", required=True)
    parser.add_argument("--build-number", type=int, required=True)
    args = parser.parse_args()
    if args.build_number < 18 or not re.fullmatch(r"sha256:[0-9a-f]{64}", args.image_id):
        parser.error("Build18+ and immutable image ID required")
    try:
        run(args)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print(f"IMAGE VERIFICATION BLOCKED: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
