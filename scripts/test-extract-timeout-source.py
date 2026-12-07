#!/usr/bin/env python3
import hashlib
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("source", Path(__file__).with_name("extract-timeout-source.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class Extraction(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.archive = self.base / "source.tar"
        self.dest = self.base / "out"
        self.dest.mkdir()

    def fixture(self, rows):
        with tarfile.open(self.archive, "w") as tar:
            for name, kind in rows:
                t = tarfile.TarInfo(name)
                t.type, t.mode = kind, 0o4755
                if kind == tarfile.REGTYPE:
                    t.size = 1
                    tar.addfile(t, io.BytesIO(b"x"))
                else:
                    t.linkname = "../outside"
                    tar.addfile(t)
        return hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def test_valid(self):
        h = self.fixture([("coreutils-9.1/configure", tarfile.REGTYPE)])
        m.extract(self.archive, self.dest, "9.1", h)
        p = self.dest / "coreutils-9.1/configure"
        self.assertEqual(p.read_bytes(), b"x")
        self.assertEqual(p.stat().st_mode & 0o7777, 0o755)

    def test_release_dependency_mtimes(self):
        with tarfile.open(self.archive, "w") as tar:
            for name, mtime in [("configure", 1000000200), ("configure.ac", 1000000100), ("Makefile.in", 1000000200), ("Makefile.am", 1000000100)]:
                t = tarfile.TarInfo("coreutils-9.1/" + name)
                t.size, t.mtime, t.mode = 1, mtime, 0o755
                tar.addfile(t, io.BytesIO(b"x"))
        h = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        m.extract(self.archive, self.dest, "9.1", h)
        root = self.dest / "coreutils-9.1"
        for generated, source in [("configure", "configure.ac"), ("Makefile.in", "Makefile.am")]:
            self.assertEqual((root / generated).stat().st_mtime, 1000000200)
            self.assertEqual((root / source).stat().st_mtime, 1000000100)

    def test_bad_digest(self):
        self.fixture([("coreutils-9.1/configure", tarfile.REGTYPE)])
        with self.assertRaises(ValueError):
            m.extract(self.archive, self.dest, "9.1", "0"*64)
        self.assertFalse(list(self.dest.iterdir()))

    def test_bad_paths_types_and_duplicates(self):
        for rows in [
            [("/outside", tarfile.REGTYPE)],
            [("coreutils-9.1/../outside", tarfile.REGTYPE)],
            [("other/configure", tarfile.REGTYPE)],
            [("coreutils-9.1/link", tarfile.SYMTYPE)],
            [("coreutils-9.1/link", tarfile.LNKTYPE)],
            [("coreutils-9.1/fifo", tarfile.FIFOTYPE)],
            [("coreutils-9.1/file", tarfile.REGTYPE), ("coreutils-9.1/file", tarfile.REGTYPE)],
            [("coreutils-9.1/file", tarfile.REGTYPE), ("coreutils-9.1/file/child", tarfile.REGTYPE)],
        ]:
            with self.subTest(rows=rows):
                h = self.fixture(rows)
                with self.assertRaises(ValueError):
                    m.extract(self.archive, self.dest, "9.1", h)
                self.assertFalse(list(self.dest.iterdir()))

    def test_existing_destination(self):
        h = self.fixture([("coreutils-9.1/configure", tarfile.REGTYPE)])
        (self.dest / "existing").write_text("preserve")
        with self.assertRaises(ValueError):
            m.extract(self.archive, self.dest, "9.1", h)


if __name__ == "__main__":
    unittest.main()
