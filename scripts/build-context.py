#!/usr/bin/env python3
"""Verify a frozen build receipt and emit non-secret firmware identity metadata.

Checks archived source members against the build workspace. Generated files
outside the archive are not attested; the host must use a private workspace
and select the recorded image ID. No build or network operations are performed.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import stat
import tarfile
import sys

spec = importlib.util.spec_from_file_location(
    "build_input_manifest", Path(__file__).with_name("build-input-manifest.py"))
manifest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manifest)


def load(path):
    return json.loads(path.read_text(encoding="utf-8"),
                      object_pairs_hook=manifest.unique_object)


def freeze(receipt, archive, stock, key, image, number, timeout_receipt):
    manifest.verify(receipt, archive, stock, image, number)
    return {"schema_version": 2, "inputs": receipt,
            "operator_public_key_sha256": manifest.digest(key),
            "timeout_receipt_sha256": manifest.digest(timeout_receipt)}


def metadata(context, archive, stock, key, image, number, timeout_receipt):
    if not isinstance(context, dict) or context.keys() != {
            "schema_version", "inputs", "operator_public_key_sha256", "timeout_receipt_sha256"}:
        raise ValueError("invalid build context fields")
    if type(context["schema_version"]) is not int or context["schema_version"] != 2:
        raise ValueError("invalid build context version")
    receipt = context["inputs"]
    manifest.verify(receipt, archive, stock, image, number)
    if context["operator_public_key_sha256"] != manifest.digest(key):
        raise ValueError("operator public-key input changed")
    if context["timeout_receipt_sha256"] != manifest.digest(timeout_receipt):
        raise ValueError("qualified timeout receipt changed")
    return {"git_commit": receipt["commit"], "git_branch": receipt["branch"],
            "git_tree": receipt["tree"],
            "source_archive_sha256": receipt["source_archive_sha256"],
            "stock_sha256": receipt["stock_sha256"],
            "toolchain_image_id": receipt["toolchain_image_id"],
            "timeout_receipt_sha256": context["timeout_receipt_sha256"]}


def verify_source(archive, workspace, number, *, exact=False):
    # Git archives contain directories, regular files and symlinks only.
    # Do not follow archived symlinks or symlinked parents when checking bytes.
    workspace = workspace.resolve(strict=True)
    seen = set()
    with tarfile.open(archive, "r:") as tar:
        for member in tar:
            rel = PurePosixPath(member.name)
            if rel.is_absolute() or not rel.parts or ".." in rel.parts:
                raise ValueError("unsafe archive path")
            if rel in seen:
                raise ValueError("duplicate archive member")
            seen.add(rel)
            path = workspace.joinpath(*rel.parts)
            for parent in path.parents:
                if parent == workspace:
                    break
                if not stat.S_ISDIR(parent.lstat().st_mode):
                    raise ValueError(f"source parent is not a directory: {rel}")
            mode = path.lstat().st_mode
            if member.isdir():
                ok = stat.S_ISDIR(mode)
            elif member.issym():
                ok = stat.S_ISLNK(mode) and path.readlink().as_posix() == member.linkname
            elif member.isfile() and stat.S_ISREG(mode):
                if rel.as_posix() == "BUILD":
                    # The operator explicitly selects this one mutable input.
                    ok = path.read_text(encoding="ascii") == f"{number}\n"
                else:
                    stream = tar.extractfile(member)
                    h = hashlib.sha256()
                    with stream:
                        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                            h.update(chunk)
                    ok = (h.hexdigest() == manifest.digest(path) and
                          bool(mode & 0o111) == bool(member.mode & 0o111))
            else:
                ok = False
            if not ok:
                raise ValueError(f"source member differs: {rel}")
    if not seen:
        raise ValueError("empty source archive")
    if exact:
        # Freshly extracted workspace: no injected/untracked files are
        # permitted. Implicit archive parents are legal directories.
        expected = set(seen)
        for rel in seen:
            expected.update(parent for parent in rel.parents if parent.parts)
        def entries(directory):
            for child in directory.iterdir():
                rel = PurePosixPath(child.relative_to(workspace).as_posix())
                if rel not in expected:
                    raise ValueError(f"unexpected source member: {rel}")
                if stat.S_ISDIR(child.lstat().st_mode):
                    entries(child)
        entries(workspace)
    build = workspace / "BUILD"
    if not stat.S_ISREG(build.lstat().st_mode) or build.read_text(encoding="ascii") != f"{number}\n":
        raise ValueError("build number file differs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    for action in ("freeze", "verify"):
        p = sub.add_parser(action)
        p.add_argument("--context", type=Path, required=True)
        p.add_argument("--archive", type=Path, required=True)
        p.add_argument("--stock", type=Path, required=True)
        p.add_argument("--public-key", type=Path, required=True)
        p.add_argument("--timeout-receipt", type=Path, required=True)
        p.add_argument("--image-id", required=True)
        p.add_argument("--build-number", type=int, required=True)
        if action == "freeze":
            p.add_argument("--receipt", type=Path, required=True)
        else:
            p.add_argument("--workspace", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.action == "freeze":
            context = freeze(load(args.receipt), args.archive, args.stock,
                             args.public_key, args.image_id, args.build_number, args.timeout_receipt)
            with args.context.open("x", encoding="utf-8") as out:
                json.dump(context, out, indent=2, sort_keys=True)
                out.write("\n")
        else:
            values = metadata(load(args.context), args.archive, args.stock,
                              args.public_key, args.image_id, args.build_number, args.timeout_receipt)
            verify_source(args.archive, args.workspace, args.build_number)
            for name, value in values.items():
                print(f"{name}={value}")
        return 0
    except (OSError, ValueError, tarfile.TarError) as exc:
        print(f"BUILD CONTEXT FAILED: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
