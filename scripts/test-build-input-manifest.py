#!/usr/bin/env python3
"""Host-only provenance tests; fake stock data and a disposable Git repo."""
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "manifest", Path(__file__).with_name("build-input-manifest.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", module.BRANCH)
        (self.repo / "source.txt").write_text("synthetic source\n")
        self.git("add", "source.txt")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "-qm", "fixture")
        self.commit = self.git("rev-parse", "HEAD").strip()
        self.archive = self.root / "source.tar"
        self.archive.write_bytes(subprocess.check_output(
            ["git", "-C", str(self.repo), "archive", "--format=tar", self.commit]))
        self.stock = self.root / "dummy-stock.bin"
        self.stock.write_bytes(b"synthetic stock, not firmware")
        self.image = "sha256:" + "a" * 64

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], text=True)

    def record(self):
        return module.record(self.repo, self.commit, self.archive, self.stock, self.image, 6)

    def verify(self, manifest, image=None, number=6):
        return module.verify(manifest, self.archive, self.stock, image or self.image, number)

    def test_round_trip(self):
        data = self.record()
        self.assertTrue(self.verify(json.loads(json.dumps(data))))
        self.assertEqual(data["tree"], self.git("rev-parse", "HEAD^{tree}").strip())

    def test_mutated_stock(self):
        data = self.record()
        self.stock.write_bytes(b"different stock")
        with self.assertRaises(ValueError):
            self.verify(data)

    def test_mutated_archive(self):
        data = self.record()
        with self.archive.open("ab") as out:
            out.write(b"tampered")
        with self.assertRaises(ValueError):
            self.record()
        with self.assertRaises(ValueError):
            self.verify(data)

    def test_dirty_checkout(self):
        (self.repo / "extra.txt").write_text("untracked")
        with self.assertRaises(ValueError):
            self.record()
        (self.repo / "extra.txt").unlink()
        (self.repo / "source.txt").write_text("modified")
        with self.assertRaises(ValueError):
            self.record()

    def test_wrong_branch_and_commit(self):
        self.git("checkout", "-qb", "other")
        with self.assertRaises(ValueError):
            self.record()
        self.git("checkout", "-q", module.BRANCH)
        self.commit = "0" * 40
        with self.assertRaises(ValueError):
            self.record()

    def test_wrong_image_or_number(self):
        data = self.record()
        for image, number in [("latest", 6), ("sha256:" + "b" * 64, 6), (self.image, 7)]:
            with self.assertRaises(ValueError):
                self.verify(data, image, number)

    def test_bad_schema(self):
        data = self.record()
        for changes in [{"schema_version": True}, {"build_number": True}, {"commit": "short"},
                        {"stock_sha256": None}, {"extra": "unexpected"}]:
            with self.assertRaises(ValueError):
                self.verify(dict(data, **changes))
        with self.assertRaises(ValueError):
            json.loads('{"commit":"a","commit":"b"}', object_pairs_hook=module.unique_object)

    def test_existing_receipt_not_overwritten(self):
        receipt = self.root / "manifest.json"
        receipt.write_text("preserve this receipt")
        args = ["python3", str(Path(module.__file__)), "record", "--repo", str(self.repo),
                "--commit", self.commit, "--archive", str(self.archive), "--stock", str(self.stock),
                "--image-id", self.image, "--build-number", "6", "--manifest", str(receipt)]
        result = subprocess.run(args, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(receipt.read_text(), "preserve this receipt")


if __name__ == "__main__":
    unittest.main()
