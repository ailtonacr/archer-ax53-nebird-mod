#!/usr/bin/env python3
"""Unit-only validation of the release-evidence contract."""
import copy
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
        self.context = {"inputs": {"build_number": 18}}
        self.receipt = {
            "schema_version": 1, "build_number": 18, "inputs": self.context["inputs"],
            "image_sha256": self.sha, "image_bytes": 40000000,
            "geometry": {"LEB_SIZE": 126976, "KERNEL_PEBS": 17, "ROOTFS_PEBS": 300,
                         "PARTITION_SIZE_BYTES": 44040192, "ubi_bytes": 40000000,
                         "kernel_sha256": self.sha},
            "native_sha256": dict.fromkeys(release.REQUIRED_NATIVE, self.sha),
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


if __name__ == "__main__":
    unittest.main()
