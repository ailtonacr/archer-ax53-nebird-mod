#!/usr/bin/env python3
"""Synthetic source archive and build receipt tests, no firmware or Docker."""
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "context", Path(__file__).with_name("build-context.py"))
context = importlib.util.module_from_spec(spec)
spec.loader.exec_module(context)


class ContextTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", context.manifest.BRANCH)
        (self.repo / "BUILD").write_text("1\n")
        (self.repo / "scripts").mkdir()
        source = self.repo / "scripts/task.sh"
        source.write_text("#!/bin/sh\nexit 0\n")
        source.chmod(0o755)
        (self.repo / "alias").symlink_to("scripts/task.sh")
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "-qm", "fixture")
        self.commit = self.git("rev-parse", "HEAD").strip()
        self.archive = self.root / "source.tar"
        self.archive.write_bytes(subprocess.check_output(
            ["git", "-C", str(self.repo), "archive", "--format=tar", self.commit]))
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()
        subprocess.run(["tar", "-xf", str(self.archive), "-C", str(self.workspace)], check=True)
        (self.workspace / "BUILD").write_text("6\n")
        self.stock = self.root / "stock.bin"
        self.stock.write_bytes(b"synthetic stock")
        self.key = self.root / "fixture.pub"
        self.key.write_bytes(b"synthetic public input, not a credential")
        self.image = "sha256:" + "a" * 64
        self.timeout_receipt = self.root / "timeout.json"
        self.timeout_receipt.write_text("synthetic artifact receipt")
        self.receipt = context.manifest.record(
            self.repo, self.commit, self.archive, self.stock, self.image, 6)
        self.frozen = context.freeze(self.receipt, self.archive, self.stock, self.key, self.image, 6, self.timeout_receipt)

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], text=True)

    def verify(self):
        return context.metadata(self.frozen, self.archive, self.stock, self.key, self.image, 6, self.timeout_receipt)

    def verify_source(self):
        context.verify_source(self.archive, self.workspace, 6)

    def test_verified_identity(self):
        self.verify_source()
        data = self.verify()
        self.assertEqual(data["git_commit"], self.commit)
        self.assertEqual(data["git_branch"], context.manifest.BRANCH)
        self.assertEqual(data["toolchain_image_id"], self.image)
        self.assertNotIn("operator_public_key_sha256", data)
        self.assertEqual(data["timeout_receipt_sha256"], context.manifest.digest(self.timeout_receipt))

    def test_exact_fresh_workspace_rejects_untracked_members(self):
        context.verify_source(self.archive, self.workspace, 6, exact=True)
        extra = self.workspace / "scripts/untracked.sh"
        extra.write_text("not archived")
        with self.assertRaises(ValueError):
            context.verify_source(self.archive, self.workspace, 6, exact=True)
        # Later build verification allows generated tools by design.
        context.verify_source(self.archive, self.workspace, 6)

    def test_timeout_receipt_changed(self):
        self.timeout_receipt.write_text("replacement receipt")
        with self.assertRaises(ValueError):
            self.verify()

    def test_public_input_changed(self):
        self.key.write_bytes(b"different fixture")
        with self.assertRaises(ValueError):
            self.verify()

    def test_source_modified(self):
        (self.workspace / "scripts/task.sh").write_text("different source")
        with self.assertRaises(ValueError):
            self.verify_source()

    def test_mode_modified(self):
        (self.workspace / "scripts/task.sh").chmod(0o644)
        with self.assertRaises(ValueError):
            self.verify_source()

    def test_missing_source(self):
        (self.workspace / "scripts/task.sh").unlink()
        with self.assertRaises(OSError):
            self.verify_source()

    def test_wrong_symlink(self):
        alias = self.workspace / "alias"
        alias.unlink()
        alias.symlink_to("BUILD")
        with self.assertRaises(ValueError):
            self.verify_source()

    def test_symlinked_parent(self):
        path = self.workspace / "scripts"
        path.rename(self.root / "outside")
        path.symlink_to(self.root / "outside")
        with self.assertRaises(ValueError):
            self.verify_source()

    def test_build_override(self):
        (self.workspace / "BUILD").write_text("7\n")
        with self.assertRaises(ValueError):
            self.verify_source()

    def test_duplicate_context_fields(self):
        path = self.root / "duplicate.json"
        path.write_text('{"schema_version":1,"schema_version":1}')
        with self.assertRaises(ValueError):
            context.load(path)

    def test_context_schema(self):
        self.frozen["schema_version"] = True
        with self.assertRaises(ValueError):
            self.verify()

    def test_cli_no_overwrite_and_metadata(self):
        receipt = self.root / "receipt.json"
        receipt.write_text(json.dumps(self.receipt))
        frozen = self.root / "context.json"
        script = str(Path(context.__file__))
        flags = ["--context", str(frozen), "--archive", str(self.archive),
                 "--stock", str(self.stock), "--public-key", str(self.key),
                 "--image-id", self.image, "--build-number", "6",
                 "--timeout-receipt", str(self.timeout_receipt)]
        freeze = ["python3", script, "freeze", "--receipt", str(receipt)] + flags
        subprocess.run(freeze, check=True, capture_output=True)
        before = frozen.read_bytes()
        result = subprocess.run(freeze, capture_output=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(frozen.read_bytes(), before)
        verify = ["python3", script, "verify", "--workspace", str(self.workspace)] + flags
        result = subprocess.run(verify, check=True, capture_output=True, text=True)
        self.assertIn(f"git_commit={self.commit}\n", result.stdout)
        (self.workspace / "scripts/task.sh").write_text("modified")
        result = subprocess.run(verify, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
