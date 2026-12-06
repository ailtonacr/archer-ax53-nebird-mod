#!/usr/bin/env python3
"""Synthetic archives and closed-gate tests; no Docker or firmware invocation."""
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("prepare", Path(__file__).with_name("prepare-final-build.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class PreparationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.archive = self.root / "source.tar"
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()

    def make_tar(self, records):
        with tarfile.open(self.archive, "w") as tar:
            for name, kind, value in records:
                entry = tarfile.TarInfo(name)
                entry.type = kind
                if name == "nested/task":
                    entry.mode = 0o4755
                if kind == tarfile.REGTYPE:
                    entry.size = len(value)
                    tar.addfile(entry, io.BytesIO(value))
                else:
                    if kind in (tarfile.SYMTYPE, tarfile.LNKTYPE):
                        entry.linkname = value
                    tar.addfile(entry)

    def test_stock_symlink_leaf(self):
        self.make_tar([("rootfs/etc", tarfile.DIRTYPE, None),
                       ("rootfs/etc/TZ", tarfile.SYMTYPE, "/tmp/TZ"),
                       ("BUILD", tarfile.REGTYPE, b"1\n")])
        m.extract_source(self.archive, self.workspace)
        self.assertEqual((self.workspace / "rootfs/etc/TZ").readlink().as_posix(), "/tmp/TZ")
        self.assertEqual((self.workspace / "BUILD").read_bytes(), b"1\n")

    def test_materialize_files_before_symlinks_and_strip_special_bits(self):
        self.make_tar([("nested/link", tarfile.SYMTYPE, "../BUILD"),
                       ("nested/task", tarfile.REGTYPE, b"task"),
                       ("BUILD", tarfile.REGTYPE, b"1\n")])
        m.extract_source(self.archive, self.workspace)
        self.assertEqual((self.workspace / "nested/link").readlink().as_posix(), "../BUILD")
        self.assertEqual((self.workspace / "nested/task").read_bytes(), b"task")
        self.assertEqual((self.workspace / "nested/task").stat().st_mode & 0o7777, 0o755)
        self.assertEqual((self.workspace / "nested").stat().st_mode & 0o7777, 0o755)

    def test_bad_archives_write_nothing(self):
        for records in (
            [("../outside", tarfile.REGTYPE, b"x")],
            [("/absolute", tarfile.REGTYPE, b"x")],
            [("a", tarfile.REGTYPE, b"x"), ("a", tarfile.REGTYPE, b"y")],
            [("a", tarfile.SYMTYPE, "/tmp"), ("a/child", tarfile.REGTYPE, b"x")],
            [("a/child", tarfile.REGTYPE, b"x"), ("a", tarfile.SYMTYPE, "/tmp")],
            [("a", tarfile.LNKTYPE, "outside")],
            [("a", tarfile.FIFOTYPE, None)],
        ):
            self.make_tar(records)
            with self.assertRaises(ValueError):
                m.extract_source(self.archive, self.workspace)
            self.assertEqual(list(self.workspace.iterdir()), [])

    def test_nonempty_workspace_refused(self):
        (self.workspace / "existing").write_text("preserve")
        self.make_tar([("BUILD", tarfile.REGTYPE, b"1\n")])
        with self.assertRaises(ValueError):
            m.extract_source(self.archive, self.workspace)
        self.assertEqual((self.workspace / "existing").read_text(), "preserve")

    def test_gate_precedes_any_command(self):
        repo = self.root / "repo"
        repo.mkdir()
        (repo / "CHECKLIST.md").write_text("fixture")
        output = self.root / "output"
        with patch.object(m.gate, "blockers", return_value=[("A10", "Parcial")]), patch.object(m, "command") as cmd:
            with self.assertRaises(ValueError):
                m.prepare(SimpleNamespace(repo=repo, output=output))
            cmd.assert_not_called()
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
