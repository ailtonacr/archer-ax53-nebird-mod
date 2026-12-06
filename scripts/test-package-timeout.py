#!/usr/bin/env python3
"""Synthetic ELF and receipt tests. No fixture is executed or treated as real ARM evidence."""
import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('package_timeout', Path(__file__).with_name('package-timeout.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def fake_elf(machine=40, segment=1, flags=0x05000000, entry=0x10000):
    ident = b'\x7fELF\x01\x01\x01' + bytes(9)
    header = struct.pack('<HHIIIIIHHHHHH', 2, machine, 1, entry, 52, 0, flags, 52, 32, 1, 0, 0, 0)
    phdr = struct.pack('<IIIIIIII', segment, 0, 0x10000, 0x10000, 84, 84, 5, 4096)
    return ident + header + phdr


class PackageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.binary = self.root / 'timeout'
        self.binary.write_bytes(fake_elf())
        self.source = self.root / 'source.tar'
        self.source.write_bytes(b'synthetic source archive')
        self.license = self.root / 'COPYING'
        self.license.write_text('GNU GENERAL PUBLIC LICENSE\nsynthetic fixture')
        self.report = self.root / 'report'
        self.report.write_text(f'{m.SUCCESS}\ntimeout_contract=2\nmachine=armv7l\ntimeout_sha256={m.digest(self.binary)}\n')
        self.data = m.receipt(self.binary, self.source, self.license, self.report, '9.1')
        self.receipt = self.root / 'receipt.json'
        self.receipt.write_text(json.dumps(self.data))
        self.fs = self.root / 'rootfs'
        self.fs.mkdir()

    def verify(self):
        return m.verify(self.receipt, self.binary, self.source, self.license, self.report)

    def stage(self):
        m.stage(self.fs, self.binary, self.license, self.receipt, self.verify())

    def test_round_trip(self):
        self.assertEqual(self.verify(), self.data)
        self.stage()
        dest = self.fs / 'usr/bin/timeout'
        self.assertEqual(dest.read_bytes(), self.binary.read_bytes())
        self.assertEqual(dest.stat().st_mode & 0o777, 0o755)
        self.assertEqual((self.fs / 'usr/share/licenses/ax53-timeout/receipt.json').read_bytes(), self.receipt.read_bytes())
        with self.assertRaises(ValueError):
            self.stage()

    def test_invalid_elf(self):
        for data in (fake_elf(machine=62), fake_elf(segment=3), fake_elf(segment=2), fake_elf(flags=0), fake_elf(entry=0), b'garbage'):
            self.binary.write_bytes(data)
            with self.assertRaises(ValueError):
                m.validate_elf(self.binary)

    def test_report_must_match_arm_and_hash(self):
        old = self.report.read_text()
        for bad in (old.replace('armv7l', 'x86_64'), old.replace(self.data['binary_sha256'], '0'*64), old+'extra\n'):
            self.report.write_text(bad)
            with self.assertRaises(ValueError):
                self.verify()

    def test_mutation(self):
        for path in (self.source, self.license, self.binary):
            before = path.read_bytes()
            path.write_bytes(before+b'x')
            with self.assertRaises(ValueError):
                self.verify()
            path.write_bytes(before)

    def test_symlink(self):
        outside = self.root / 'outside'
        outside.mkdir()
        (self.fs / 'usr').symlink_to(outside)
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(list(outside.iterdir()), [])

    def test_bad_receipt(self):
        for data in (dict(self.data, schema_version=True), dict(self.data, extra=1), dict(self.data, binary_sha256='0'*64)):
            self.receipt.write_text(json.dumps(data))
            with self.assertRaises(ValueError):
                self.verify()
        self.receipt.write_text('{"schema_version":1,"schema_version":1}')
        with self.assertRaises(ValueError):
            self.verify()


if __name__ == '__main__':
    unittest.main()
