#!/usr/bin/env python3
"""Unit-only isolated filesystem fixture for evidence kit generation."""
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "kit", Path(__file__).with_name("prepare-ecm-evidence-kit.py"))
kit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kit)


class KitTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.commit = "a" * 40
        self.tree = "b" * 40
        self.output = self.root / "kit"

    def git(self, repo, *args):
        if args[0] == "rev-parse":
            return ((self.tree if args[-1].endswith("^{tree}") else self.commit) + "\n").encode()
        raise AssertionError(args)

    def prepare(self):
        with patch.object(kit, "git", self.git), \
                patch.object(kit.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                patch.object(kit, "read_committed", side_effect=lambda r, c, p: p.encode()):
            return kit.prepare(self.repo, self.commit, self.output)

    def test_complete_manifest(self):
        result = self.prepare()
        self.assertEqual(set(result["files"]), set(kit.FILES.values()))
        self.assertIn("offload-policy.sh", result["files"])
        self.assertFalse(result["installation_authorized"])
        for line in (self.output / "SHA256SUMS").read_text().splitlines():
            digest, name = line.split("  ", 1)
            self.assertEqual(digest, kit.sha((self.output / name).read_bytes()))
        self.assertEqual(json.loads((self.output / "manifest.json").read_text()), result)
        with self.assertRaises(ValueError):
            self.prepare()

    def test_missing_source_does_not_publish(self):
        with patch.object(kit, "git", self.git), \
                patch.object(kit.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                patch.object(kit, "read_committed", side_effect=ValueError("missing")):
            with self.assertRaises(ValueError):
                kit.prepare(self.repo, self.commit, self.output)
        self.assertFalse(self.output.exists())

    def test_reject_unpinned_commit(self):
        with self.assertRaises(ValueError):
            kit.prepare(self.repo, "HEAD", self.output)


if __name__ == "__main__":
    unittest.main()
