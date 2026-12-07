#!/usr/bin/env python3
"""Extract the hash-pinned GNU release source into a new empty workspace.
No compiler, network access or firmware operation; Python 3.11 compatible.
"""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import sys
import tarfile


def extract(archive, destination, version, expected):
    if not re.fullmatch(r"[0-9a-f]{64}", expected) or not re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", version):
        raise ValueError("invalid source identity")
    if not stat.S_ISREG(archive.lstat().st_mode):
        raise ValueError("source must be a regular file")
    if not stat.S_ISDIR(destination.lstat().st_mode) or any(destination.iterdir()):
        raise ValueError("destination must be an empty real directory")
    # Use the same open stream for the digest and extraction. Source is a
    # private trusted input; never accept archive paths or special types.
    with archive.open("rb") as stream:
        h = hashlib.file_digest(stream, "sha256")
        if h.hexdigest() != expected:
            raise ValueError("source digest mismatch")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:*") as tar:
            entries, directories = {}, set()
            for member in tar.getmembers():
                name = PurePosixPath(member.name)
                if (name.is_absolute() or not name.parts or ".." in name.parts
                        or name.parts[0] != "coreutils-" + version or name in entries
                        or not (member.isfile() or member.isdir())):
                    raise ValueError("unexpected source archive path/type")
                entries[name] = member
                directories.update(parent for parent in name.parents if parent.parts)
                if member.isdir():
                    directories.add(name)
            if any(name in entries and not entries[name].isdir() for name in directories):
                raise ValueError("non-directory source ancestor")
            for name in sorted(directories, key=lambda p: (len(p.parts), str(p))):
                destination.joinpath(*name.parts).mkdir(mode=0o700)
            for name, member in entries.items():
                if member.isfile():
                    path = destination.joinpath(*name.parts)
                    with tar.extractfile(member) as src, path.open("xb") as out:
                        shutil.copyfileobj(src, out)
                    path.chmod(0o755 if member.mode & 0o111 else 0o644)
                    # Preserve release dependency ordering (configure/Makefile.in).
                    # Extraction time would trigger unwanted Autotools regeneration.
                    os.utime(path, (member.mtime, member.mtime))
            for name in directories:
                destination.joinpath(*name.parts).chmod(0o755)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("version")
    parser.add_argument("sha256")
    a = parser.parse_args()
    try:
        extract(a.archive, a.destination, a.version, a.sha256)
    except (OSError, ValueError, tarfile.TarError) as exc:
        print(f"source extraction failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
