#!/usr/bin/env python3
"""Unit-only validation of the release-evidence contract."""
import copy
import hashlib
import io
import tarfile
import tempfile
import importlib.util
from pathlib import Path
import unittest

path = Path(__file__).with_name("verify-release-evidence.py")
spec = importlib.util.spec_from_file_location("release", path)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.sha = "a" * 64
        self.context = {"inputs": {"build_number": 18}, "timeout_receipt_sha256": "c" * 64}
        self.receipt = {
            "schema_version": 2, "build_number": 18, "inputs": self.context["inputs"],
            "context_sha256": release.candidate.context_digest(self.context),
            "image_sha256": self.sha, "image_bytes": 40000000,
            "geometry": {"LEB_SIZE": 126976, "KERNEL_PEBS": 17, "ROOTFS_PEBS": 300,
                         "PARTITION_SIZE_BYTES": 44040192, "ubi_bytes": 40000000,
                         "kernel_sha256": self.sha},
            "native_sha256": {**dict.fromkeys(release.REQUIRED_NATIVE, self.sha), **release.candidate.STOCK_MODULES},
            "runtime_sha256": dict.fromkeys(release.REQUIRED_RUNTIME, self.sha),
            "qualification": "image-only", "installation_authorized": False,
        }

    def check(self, receipt):
        release.verify_image_evidence(receipt, self.context, self.sha, 40000000, 18)

    def test_valid(self):
        self.check(self.receipt)

    def test_mismatches(self):
        for field, value in (("image_sha256", "b" * 64), ("image_bytes", 1),
                             ("build_number", 17), ("inputs", {}),
                             ("installation_authorized", True), ("qualification", "physical")):
            with self.subTest(field=field):
                altered = copy.deepcopy(self.receipt)
                altered[field] = value
                with self.assertRaises(ValueError):
                    self.check(altered)

    def test_incomplete_runtime(self):
        self.receipt["runtime_sha256"].pop("usr/sbin/ax53-failover")
        with self.assertRaises(ValueError):
            self.check(self.receipt)

    def test_invalid_geometry(self):
        self.receipt["geometry"]["ubi_bytes"] = 45000000
        with self.assertRaises(ValueError):
            self.check(self.receipt)

    def test_changed_context(self):
        self.context["timeout_receipt_sha256"] = "d" * 64
        with self.assertRaises(ValueError):
            self.check(self.receipt)

    def test_stock_hash_mismatch(self):
        self.receipt["native_sha256"]["lib/modules/4.4.60/ecm.ko"] = self.sha
        with self.assertRaises(ValueError):
            self.check(self.receipt)

    def test_archive_members(self):
        patch = "for file in board-adapter qualified-platform; do"
        mapping = release.candidate.runtime_source_map(patch)
        payload = b"frozen example"
        hashes = dict.fromkeys(mapping, hashlib.sha256(payload).hexdigest())
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp) / "source.tar"
            with tarfile.open(archive, "w") as out:
                for name, data in {"mods/020-managed-switch.sh": patch.encode(),
                                   **dict.fromkeys(mapping.values(), payload)}.items():
                    member = tarfile.TarInfo(name)
                    member.size = len(data)
                    out.addfile(member, io.BytesIO(data))
            self.assertEqual(release.verify_archive_runtime(archive, hashes), len(mapping))
            hashes["usr/sbin/ax53-failover"] = self.sha
            with self.assertRaises(ValueError):
                release.verify_archive_runtime(archive, hashes)
            del hashes["usr/sbin/ax53-failover"]
            with self.assertRaises(ValueError):
                release.verify_archive_runtime(archive, hashes)


if __name__ == "__main__":
    unittest.main()
