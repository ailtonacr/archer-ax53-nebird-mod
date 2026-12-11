#!/usr/bin/env python3
"""Export an immutable, offline evidence-tool kit from an explicit Git commit.

No device access, execution of exported scripts, configuration or credentials.
A kit is not physical qualification or permission to load any module.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

BRANCH = "feat/managed-switch-router-on-a-stick"
LIB = "mods/020-managed-switch-files/usr/lib/gateway-failover"
FILES = {
    f"{LIB}/process-lock.sh": "process-lock.sh",
    f"{LIB}/offload-policy.sh": "offload-policy.sh",
    f"{LIB}/offload-ecm.sh": "offload-ecm.sh",
    "scripts/ecm-isolated-lab.sh": "ecm-isolated-lab.sh",
    "scripts/collect-ecm-qualification.sh": "collect-ecm-qualification.sh",
    "scripts/ecm-benchmark-report.py": "ecm-benchmark-report.py",
    "scripts/ecm-datapath-evidence.py": "ecm-datapath-evidence.py",
    "scripts/failover-telemetry-report.py": "failover-telemetry-report.py",
}
SHA = re.compile(r"[0-9a-f]{40}")
STOCK_ECM = "92fb905d00b98b60e4797bf5b80a6c3b42bc0036b83868b2117c5ab01079db52"


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], timeout=15)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_committed(repo, commit, path):
    entry = git(repo, "ls-tree", commit, "--", path).decode("utf-8").rstrip("\n")
    match = re.fullmatch(r"100(?:644|755) blob ([0-9a-f]{40})\t(.+)", entry)
    require(match and match[2] == path, f"not a regular committed source: {path}")
    blob = match[1]
    size = int(git(repo, "cat-file", "-s", blob))
    require(0 < size <= 1024 * 1024, f"unexpected source size: {path}")
    data = git(repo, "cat-file", "blob", blob)
    require(len(data) == size, f"source size changed: {path}")
    return data


def prepare(repo, commit, output):
    repo = repo.resolve(strict=True)
    require(SHA.fullmatch(commit), "explicit full commit SHA required")
    require(git(repo, "rev-parse", "--verify", f"{commit}^{{commit}}").decode().strip() == commit,
            "commit identity mismatch")
    # Require membership in the development history, not a dirty checkout.
    require(subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor",
                            commit, f"refs/heads/{BRANCH}"], timeout=15).returncode == 0,
            "commit is not in the Build18 development history")
    tree = git(repo, "rev-parse", f"{commit}^{{tree}}").decode().strip()
    require(SHA.fullmatch(tree), "invalid source tree")
    output = output.absolute()
    require(not output.resolve().is_relative_to(repo), "kit must be outside source checkout")
    require(not output.exists() and not output.is_symlink(), "output already exists")
    payload = {name: read_committed(repo, commit, path) for path, name in FILES.items()}
    manifest = {
        "schema": 1, "branch": BRANCH, "commit": commit, "tree": tree,
        "kernel": "4.4.60", "stock_ecm_sha256": STOCK_ECM,
        "files": {name: {"source": path, "sha256": sha(payload[name])}
                  for path, name in sorted(FILES.items())},
        "qualification": "not-proven", "installation_authorized": False,
    }
    payload["manifest.json"] = (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()
    payload["README.txt"] = (
        "Build18 native ECM evidence kit\n"
        f"Source: {commit}\nTree: {tree}\n"
        "This export does not establish physical isolation, device compatibility or approval.\n"
        "Follow the existing isolated-bench runbook and independent recovery requirements.\n"
        "Verify SHA256SUMS before reviewing any exported file.\n"
        "Never execute the trial on the active network or automatically reconnect after a trial.\n"
        "The installed process-lock helper must match the kit, and the stock module hash must match.\n"
        "Use the analysis scripts offline; no qualification receipt is produced.\n"
        "No device configuration, credentials, firmware image or installation script is exported.\n"
    ).encode()
    payload["SHA256SUMS"] = "".join(f"{sha(data)}  {name}\n"
                                     for name, data in sorted(payload.items())).encode()
    # Stage all outputs before publishing; never modify an existing kit.
    with tempfile.TemporaryDirectory(prefix=".ax53-evidence-", dir=output.parent) as tmp:
        stage = Path(tmp) / "kit"
        stage.mkdir(mode=0o700)
        for name, data in payload.items():
            with (stage / name).open("xb") as stream:
                stream.write(data)
            (stage / name).chmod(0o600)
        output.mkdir(mode=0o700, exist_ok=False)
        # An incomplete export is visibly incomplete (checksum list last).
        for name in sorted(payload.keys() - {"SHA256SUMS"}):
            (stage / name).rename(output / name)
        (stage / "SHA256SUMS").rename(output / "SHA256SUMS")
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = prepare(args.repo, args.commit, args.output)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"KIT EXPORT BLOCKED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
