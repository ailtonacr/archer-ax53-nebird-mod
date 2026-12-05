#!/usr/bin/env python3
"""Exercise the compiled tool only on synthetic disposable firmware blobs."""
import hashlib
import pathlib
import struct
import subprocess
import sys
import tempfile

binary = pathlib.Path(sys.argv[1]).resolve(strict=True)
salt = bytes.fromhex("7a2b15ed9b98596de504ab44ac2a9f4e")
with tempfile.TemporaryDirectory() as d:
    base = pathlib.Path(d)
    image = base / "image.bin"
    payload = bytes(range(256)) * 64
    original = bytes(20) + payload
    image.write_bytes(original)
    subprocess.run([binary, image], check=True)
    expected = struct.pack(">I", len(original)) + hashlib.md5(salt + payload).digest() + payload
    assert image.read_bytes() == expected
    subprocess.run([binary, image], check=True)
    assert image.read_bytes() == expected
    for length in (0, 1, 19, 20):
        bad = base / "bad.bin"
        data = bytes(length)
        bad.write_bytes(data)
        assert subprocess.run([binary, bad]).returncode != 0
        assert bad.read_bytes() == data
    link = base / "link.bin"
    link.symlink_to(image)
    assert subprocess.run([binary, link]).returncode != 0
    assert link.is_symlink() and image.read_bytes() == expected
    assert subprocess.run([binary, base]).returncode != 0
    assert not list(base.glob("*.md5fix.*"))
print("OK: md5-fix exact checksum, invalid input and atomic replacement")
