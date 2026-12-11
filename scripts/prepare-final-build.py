#!/usr/bin/env python3
"""Prepare a private, frozen firmware workspace. Does not execute a build.

The caller supplies an already installed Docker image and externally qualified
ARM timeout artifacts. No image pull, package installation, firmware mutation,
GitHub Actions or tags. The prepared command runs only when explicitly invoked.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tarfile

HERE = Path(__file__).resolve().parent
def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / (name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

gate = load("check-build-gate")
context = load("build-context")
package = load("package-timeout")


def command(*args):
    return subprocess.check_output(list(map(str, args)), text=True).strip()


def regular(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError("input must be a regular non-symlink file: " + str(path))
    return path.resolve(strict=True)


def write_new(path, content):
    with path.open("x", encoding="utf-8") as out:
        out.write(content)


def extract_source(archive, workspace):
    # Stock rootfs legitimately contains absolute symlink TARGETS. Preserve
    # them as data, but reject any member under a symlink/non-directory and
    # any absolute/traversing member NAME. No archive member may follow a link.
    if not workspace.is_dir() or workspace.is_symlink() or any(workspace.iterdir()):
        raise ValueError("workspace must be an empty real directory")
    with tarfile.open(archive, "r:") as tar:
        members = tar.getmembers()
        entries = {}
        for member in members:
            name = PurePosixPath(member.name)
            if name.is_absolute() or not name.parts or ".." in name.parts or name in entries:
                raise ValueError("unsafe or duplicate source archive path")
            if not (member.isfile() or member.isdir() or member.issym()):
                raise ValueError("unsupported archive member")
            entries[name] = member
        for name in entries:
            for ancestor in name.parents:
                if ancestor in entries and not entries[ancestor].isdir():
                    raise ValueError("archive member under a non-directory")
        # Materialize only the validated types, without tar.extractall.
        # Python 3.11 lacks extraction filters on some distributions.
        # Directories first, regular files next, symlink leaves last. Never
        # restore archive ownership, setuid bits or follow a link target.
        directories = set()
        for name, member in entries.items():
            directories.update(a for a in name.parents if a.parts)
            if member.isdir():
                directories.add(name)
        for name in sorted(directories, key=lambda n: (len(n.parts), str(n))):
            workspace.joinpath(*name.parts).mkdir(mode=0o700, exist_ok=False)
        for name, member in entries.items():
            if not member.isfile():
                continue
            dest = workspace.joinpath(*name.parts)
            with tar.extractfile(member) as src, dest.open("xb") as out:
                shutil.copyfileobj(src, out)
            dest.chmod(0o755 if member.mode & 0o111 else 0o644)
        for name, member in entries.items():
            if member.issym():
                workspace.joinpath(*name.parts).symlink_to(member.linkname)
        for name in sorted(directories, key=lambda n: (-len(n.parts), str(n))):
            workspace.joinpath(*name.parts).chmod(0o755)


# The verifier runs from a separately extracted, frozen copy of the
# source archive, never the build workspace mutated by make firmware.
VERIFY_SCRIPTS = (
    "verify-native-candidate.py", "prepare-final-build.py",
    "build-context.py", "build-input-manifest.py",
    "check-build-gate.py", "package-timeout.py",
)
VERIFY_BOOTSTRAP = """
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile
archive = Path("/inputs/source.tar")
expected, image, number = sys.argv[1:]
with archive.open("rb") as stream:
    actual = hashlib.file_digest(stream, "sha256").hexdigest()
if actual != expected:
    raise SystemExit("frozen archive hash mismatch")
stage = Path("/verify/tools")
stage.mkdir(mode=0o700, exist_ok=False)
names = """ + repr(VERIFY_SCRIPTS) + """
with tarfile.open(archive, "r:") as source:
    members = source.getmembers()
    for name in names:
        found = [member for member in members if member.name == "scripts/" + name]
        if len(found) != 1 or not found[0].isfile() or found[0].size > 1024 * 1024:
            raise SystemExit("missing or invalid verifier source: " + name)
        with source.extractfile(found[0]) as inp, (stage / name).open("xb") as out:
            out.write(inp.read())
subprocess.run([sys.executable, str(stage / "verify-native-candidate.py"),
                "--inputs", "/inputs", "--results", "/results",
                "--output", "/verify/evidence", "--image-id", image,
                "--build-number", number], check=True)
"""


def phase_launcher(argv, directory, phase, artifact):
    """Publish the actual process exit status, without reusing an attempt."""
    if phase not in ("build", "verify"):
        raise ValueError("invalid launcher phase")
    result_dir = shlex.quote(str(directory))
    command_line = shlex.join(argv)
    marker = phase + ".exit"
    return (
        "#!/bin/sh\nset -eu\numask 077\n"
        f"results={result_dir}\n"
        '[ -d "$results" ] && [ ! -L "$results" ] || exit 1\n'
        f'mkdir "$results/.{phase}-started" || exit 1\n'
        f'[ ! -e "$results/{marker}" ] && [ ! -L "$results/{marker}" ] || exit 1\n'
        f'[ ! -e "$results/{artifact}" ] && [ ! -L "$results/{artifact}" ] || exit 1\n'
        'rc=0\n' + command_line + ' || rc=$?\n'
        f'tmp=$(mktemp "$results/{marker}.tmp.XXXXXX") || exit 1\n'
        'trap \'rm -f "$tmp"\' EXIT\n'
        f'printf "%s\\n" "$rc" > "$tmp" && mv "$tmp" "$results/{marker}" || exit 1\n'
        'exit "$rc"\n'
    )


def build_launcher(argv, results):
    return phase_launcher(argv, results, "build", "Archer-AX53-Failover-final.bin")


def prepare_verification(root, inputs, results, receipt, args):
    # Keep the historical Build14/17 workspaces unchanged.
    if args.build_number < 18:
        return
    with tarfile.open(inputs / "source.tar", "r:") as archive:
        members = archive.getmembers()
        for name in VERIFY_SCRIPTS:
            found = [member for member in members if member.name == "scripts/" + name]
            if len(found) != 1 or not found[0].isfile():
                raise ValueError("native verifier missing from frozen source: " + name)
    verify_root = root / "verification"
    verify_root.mkdir(mode=0o700)
    image = receipt["toolchain_image_id"]
    argv = [
        "docker", "run", "--rm", "--network", "none", "--cpus", str(min(args.cpus, 2)),
        "--memory", args.memory, "--memory-swap", args.memory,
        "--mount", f"type=bind,src={inputs},dst=/inputs,readonly",
        "--mount", f"type=bind,src={results},dst=/results,readonly",
        "--mount", f"type=bind,src={verify_root},dst=/verify",
        "-w", "/verify", image, "python3", "-c", VERIFY_BOOTSTRAP,
        receipt["source_archive_sha256"], image, str(args.build_number),
    ]
    write_new(root / "verify-command.sh",
              phase_launcher(argv, verify_root, "verify", "evidence"))


def prepare(args):
    repo = args.repo.resolve(strict=True)
    # Gate is evaluated on the exact clean checkout, BEFORE any output dir
    # is created or Docker is inspected. Enforce the candidate-generation phase;
    # deferred lab/recovery items remain open and block later phases.
    pending = gate.blockers((repo / "CHECKLIST.md").read_text(encoding="utf-8"), "build")
    if pending:
        raise ValueError("build gate closed: " + ", ".join(i for i, _ in pending))
    commit = command("git", "-C", repo, "rev-parse", "HEAD")
    if commit != args.commit or command("git", "-C", repo, "branch", "--show-current") != context.manifest.BRANCH:
        raise ValueError("source commit/branch changed")
    if command("git", "-C", repo, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError("source checkout is not clean")
    if HERE.parent != repo:
        raise ValueError("run the preparer from the selected clean checkout")
    paths = {name: regular(getattr(args, name)) for name in
             ("stock", "public_key", "timeout_receipt", "timeout_binary", "timeout_source",
              "timeout_license", "timeout_report")}
    if context.manifest.digest(paths["stock"]) != args.stock_sha256:
        raise ValueError("stock does not match trusted hash")
    package.verify(paths["timeout_receipt"], paths["timeout_binary"], paths["timeout_source"],
                   paths["timeout_license"], paths["timeout_report"])
    image_id = command("docker", "image", "inspect", "--format", "{{.Id}}", args.image)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", image_id):
        raise ValueError("invalid installed image ID")
    root = args.output.absolute()
    # Receipts/workspace must be outside the source checkout.
    if root.resolve().is_relative_to(repo):
        raise ValueError("output must be outside source checkout")
    root.mkdir(mode=0o700, parents=False, exist_ok=False)
    inputs, workspace, results = root / "inputs", root / "source", root / "output"
    for directory in (inputs, workspace, results):
        directory.mkdir(mode=0o700)
    for name, path in paths.items():
        shutil.copyfile(path, inputs / name)
    # Verify the copied bytes, not merely the original files.
    if context.manifest.digest(inputs / "stock") != args.stock_sha256:
        raise ValueError("copied stock hash changed")
    package.verify(inputs / "timeout_receipt", inputs / "timeout_binary",
                   inputs / "timeout_source", inputs / "timeout_license", inputs / "timeout_report")
    archive = inputs / "source.tar"
    with archive.open("xb") as out:
        subprocess.run(["git", "-C", str(repo), "archive", "--format=tar", commit],
                       stdout=out, check=True)
    receipt = context.manifest.record(repo, commit, archive, inputs / "stock",
                                      image_id, args.build_number)
    frozen = context.freeze(receipt, archive, inputs / "stock", inputs / "public_key",
                            image_id, args.build_number, inputs / "timeout_receipt")
    write_new(inputs / "manifest.json", json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    write_new(inputs / "context.json", json.dumps(frozen, indent=2, sort_keys=True) + "\n")
    extract_source(archive, workspace)
    build = workspace / "BUILD"
    if not stat.S_ISREG(build.lstat().st_mode):
        raise ValueError("BUILD must be a tracked regular file")
    build.write_text(str(args.build_number) + "\n", encoding="ascii")
    context.verify_source(archive, workspace, args.build_number, exact=True)
    if args.build_number >= 18:
        verifier = load("verify-native-candidate")
        verifier.audit_runtime_sources(workspace)
        verifier.audit_dispatch_contract(workspace)
    # Exact immutable Docker image, isolated cgroup, no network. All
    # external inputs are mounted read-only. No secrets in arguments.
    env = {"DEVSSH_AUTHORIZED_KEY_FILE": "/inputs/public_key",
           "BUILD_CONTEXT_FILE": "/inputs/context.json",
           "BUILD_SOURCE_ARCHIVE": "/inputs/source.tar",
           "BUILD_TOOLCHAIN_IMAGE_ID": image_id,
           **{"BUILD_" + name.upper(): "/inputs/" + name for name in paths if name.startswith("timeout_")}}
    argv = ["docker", "run", "--rm", "--network", "none", "--cpus", str(args.cpus),
            "--memory", args.memory, "--memory-swap", args.memory,
            "--mount", f"type=bind,src={workspace},dst=/build",
            "--mount", f"type=bind,src={inputs},dst=/inputs,readonly",
            "--mount", f"type=bind,src={results},dst=/results",
            "-w", "/build"]
    for name, value in env.items():
        argv += ["-e", name + "=" + value]
    argv += [image_id, "python3", "scripts/build-metrics.py", "/results/telemetry", "--",
             "bash", "-euc",
             "make tools && make firmware BUILD_WORKSPACE_CONFIRMED=1 STOCK=/inputs/stock "
             "FIRMWARE_OUTPUT=/results/Archer-AX53-Failover-final.bin"]
    launcher = build_launcher(argv, results) if args.build_number >= 18 else (
        "#!/bin/sh\nset -eu\nexec " + shlex.join(argv) + "\n")
    write_new(root / "build-command.sh", launcher)
    prepare_verification(root, inputs, results, receipt, args)
    # Not executable by default. Operator explicitly runs it when ready.
    print("Prepared:", root, "commit:", commit, "image:", image_id)
    print("No firmware build executed. Review frozen inputs before running build-command.sh; installation requires separate gates.")
    return root


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("repo", "output", "stock", "public-key", "timeout-receipt", "timeout-binary",
                 "timeout-source", "timeout-license", "timeout-report"):
        p.add_argument("--" + name, required=True, type=Path)
    p.add_argument("--stock-sha256", required=True)
    p.add_argument("--commit", required=True)
    p.add_argument("--image", required=True)
    p.add_argument("--build-number", required=True, type=int)
    p.add_argument("--cpus", type=int, default=4)
    p.add_argument("--memory", default="6g")
    a = p.parse_args()
    if not re.fullmatch(r"[0-9a-f]{64}", a.stock_sha256) or not re.fullmatch(r"[0-9a-f]{40}", a.commit):
        p.error("exact trusted hashes required")
    if a.build_number < 1 or not 1 <= a.cpus <= 32 or not re.fullmatch(r"[1-9][0-9]*[mg]", a.memory):
        p.error("invalid build number or resource limit")
    try:
        prepare(a)
        return 0
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as exc:
        print("PREPARATION FAILED:", exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
