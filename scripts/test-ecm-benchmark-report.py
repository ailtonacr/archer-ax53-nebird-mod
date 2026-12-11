#!/usr/bin/env python3
"""Unit-only synthetic evidence; no network or hardware benchmark."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "benchmark", Path(__file__).with_name("ecm-benchmark-report.py"))
benchmark = importlib.util.module_from_spec(spec)
spec.loader.exec_module(benchmark)

BOOT = "12345678-1234-1234-1234-123456789abc"


class CaptureTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "capture.log"
        self.header = (
            f"kernel=4.4.60\nbuild=18\ngit_commit={'a' * 40}\n"
            f"git_tree={'b' * 40}\nboot_id={BOOT}\n"
            f"{benchmark.MODULE_SHA}  /lib/modules/4.4.60/ecm.ko\n"
            "ecm_debugfs=absent\n"
        )

    @staticmethod
    def sample(number, uptime, count, boot=BOOT):
        return (
            f"=== sample={number} uptime={uptime} 0.00\n"
            f"sample_boot_id={boot}\njournal=stable:FAILOVER\n"
            f"cpu0 {count} 0 0 {count} 0 0 0 0\n"
            f"br-lan: {count} 0 0 0 0 0 0 0 {count} 0 0 0 0 0 0 0\n"
            "sample_ecm=absent\n"
        )

    def read(self, body):
        self.path.write_text(self.header + body)
        return benchmark.read_router(self.path)

    def test_valid(self):
        report = self.read(self.sample(1, 1, 10) + self.sample(2, 2, 20))
        self.assertEqual(report["identity"]["boot_id"], BOOT)
        self.assertEqual(report["sample_count"], 2)
        self.assertEqual(report["cpu_busy_median_percent"]["cpu0"], 50)

    def test_gap_or_reboot(self):
        for body in (
            self.sample(1, 1, 10) + self.sample(3, 2, 20),
            self.sample(1, 1, 10) + self.sample(2, 9, 20),
            self.sample(1, 1, 10) + self.sample(2, 2, 20, boot="different"),
        ):
            with self.subTest(body=body), self.assertRaises(ValueError):
                self.read(body)

    def test_duplicate_cpu(self):
        body = self.sample(1, 1, 10) + "cpu0 10 0 0 10 0 0 0 0\n" + self.sample(2, 2, 20)
        with self.assertRaises(ValueError):
            self.read(body)

    def test_duplicate_ecm(self):
        with self.assertRaises(ValueError):
            benchmark.counter_map([("drop", "1"), ("drop", "2")])

    def test_invalid_identity(self):
        self.header = self.header.replace(benchmark.MODULE_SHA, "0" * 64)
        with self.assertRaises(ValueError):
            self.read(self.sample(1, 1, 10) + self.sample(2, 2, 20))


if __name__ == "__main__":
    unittest.main()
