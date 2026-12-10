#!/usr/bin/env python3
"""Record and verify exact inputs to the final AX53 firmware build.

No build, flash, Docker invocation, or secret collection is performed here.
Source archive must be an uncompressed 'git archive --format=tar COMMIT'.
The image ID is the immutable local Docker image ID, not a mutable tag.
"""
import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

HEX40 = re.compile(r"[0-9a-f]{40}")
HEX64 = re.compile(r"[0-9a-f]{64}")
IMAGE = re.compile(r"sha256:[0-9a-f]{64}")
BRANCH = "feat/managed-switch-router-on-a-stick"
NATIVE_BRANCH = "feat/build19-native-first"


def branch_for_build(number):
    if type(number) is not int or number < 1:
        raise ValueError("invalid build number")
    return NATIVE_BRANCH if number >= 19 else BRANCH


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args],
                                   text=True).strip()


def git_archive_digest(repo, commit):
    h = hashlib.sha256()
    with subprocess.Popen(["git", "-C", str(repo), "archive", "--format=tar", commit],
                          stdout=subprocess.PIPE) as proc:
        for chunk in iter(lambda: proc.stdout.read(1024 * 1024), b""):
            h.update(chunk)
        if proc.wait():
            raise ValueError("git archive failed")
    return h.hexdigest()


def record(repo, commit, archive, stock, image_id, build_number):
    if not HEX40.fullmatch(commit) or not IMAGE.fullmatch(image_id):
        raise ValueError("expected full Git SHA and immutable Docker image ID")
    if type(build_number) is not int or build_number < 1:
        raise ValueError("invalid build number")
    if git(repo, "rev-parse", "HEAD") != commit:
        raise ValueError("source HEAD differs from requested commit")
    branch = branch_for_build(build_number)
    if git(repo, "branch", "--show-current") != branch:
        raise ValueError("unexpected source branch")
    if git(repo, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError("source checkout must be clean")
    archive_sha = digest(archive)
    if archive_sha != git_archive_digest(repo, commit):
        raise ValueError("source archive differs from the committed tree")
    return {
        "schema_version": 1,
        "branch": branch,
        "commit": commit,
        "tree": git(repo, "rev-parse", "HEAD^{tree}"),
        "build_number": build_number,
        "source_archive_sha256": archive_sha,
        "stock_sha256": digest(stock),
        "toolchain_image_id": image_id,
    }


def verify(manifest, archive, stock, image_id, build_number):
    keys = {"schema_version", "branch", "commit", "tree", "build_number",
            "source_archive_sha256", "stock_sha256", "toolchain_image_id"}
    if not isinstance(manifest, dict) or manifest.keys() != keys:
        raise ValueError("invalid manifest fields")
    if type(manifest["schema_version"]) is not int or manifest["schema_version"] != 1:
        raise ValueError("unsupported manifest schema")
    if manifest["branch"] != branch_for_build(build_number):
        raise ValueError("unexpected branch")
    for key in ("commit", "tree"):
        if not isinstance(manifest[key], str) or not HEX40.fullmatch(manifest[key]):
            raise ValueError("invalid Git identity")
    for key in ("source_archive_sha256", "stock_sha256"):
        if not isinstance(manifest[key], str) or not HEX64.fullmatch(manifest[key]):
            raise ValueError("invalid input digest")
    if not isinstance(image_id, str) or not IMAGE.fullmatch(image_id):
        raise ValueError("invalid immutable image ID")
    if type(build_number) is not int or build_number < 1 or type(manifest["build_number"]) is not int:
        raise ValueError("invalid build number")
    if manifest["toolchain_image_id"] != image_id or manifest["build_number"] != build_number:
        raise ValueError("toolchain or build number mismatch")
    if manifest["source_archive_sha256"] != digest(archive):
        raise ValueError("source archive digest mismatch")
    if manifest["stock_sha256"] != digest(stock):
        raise ValueError("stock image digest mismatch")
    return True


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    for action in ("record", "verify"):
        p = sub.add_parser(action)
        p.add_argument("--manifest", required=True, type=Path)
        p.add_argument("--archive", required=True, type=Path)
        p.add_argument("--stock", required=True, type=Path)
        p.add_argument("--image-id", required=True)
        p.add_argument("--build-number", required=True, type=int)
        if action == "record":
            p.add_argument("--repo", required=True, type=Path)
            p.add_argument("--commit", required=True)
    args = parser.parse_args()
    try:
        if args.action == "record":
            data = record(args.repo, args.commit, args.archive, args.stock,
                          args.image_id, args.build_number)
            # Never replace an existing build receipt.
            with args.manifest.open("x", encoding="utf-8") as out:
                json.dump(data, out, indent=2, sort_keys=True)
                out.write("\n")
        else:
            data = json.loads(args.manifest.read_text(encoding="utf-8"),
                              object_pairs_hook=unique_object)
            verify(data, args.archive, args.stock, args.image_id, args.build_number)
        print("OK: build input provenance", data["commit"])
        return 0
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print("PROVENANCE FAILED:", str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
