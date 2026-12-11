#!/usr/bin/env python3
"""Unit fixtures for the offline native candidate verifier; no firmware extraction."""
import gzip
import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "candidate", Path(__file__).with_name("verify-native-candidate.py"))
candidate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(candidate)


class NativeCandidateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.fw = self.root / "fw"
        self.source = self.root / "source"
        self.fw.mkdir()
        self.source.mkdir()
        self.module = "www/webpages/js/ManagedSwitchPage-AX.js.gz"
        self.bundle = "www/webpages/js/index-D26yCMJF.js.gz"
        self.js = b"const dhcp_state = 'off';\n"
        self.write(self.source, "src/web/ManagedSwitchPage-AX.js", self.js)
        self.write(self.fw, self.module, gzip.compress(self.js))
        version = hashlib.sha256(self.js).hexdigest()[:12]
        self.main = (
            '/*__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__*/'
            'name:"managedSwitch";key:"managedSwitch";'
            f'./ManagedSwitchPage-AX.js?v={version}'
        ).encode()
        self.write(self.fw, self.bundle, gzip.compress(self.main))

    @staticmethod
    def write(root, rel, data):
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def test_exact_ui(self):
        hashes = candidate.verify_spa(self.fw, self.source)
        self.assertEqual(set(hashes), {self.module, self.bundle})

    def test_wrong_module_despite_marker(self):
        self.write(self.fw, self.module, gzip.compress(self.js + b"// changed"))
        with self.assertRaises(ValueError):
            candidate.verify_spa(self.fw, self.source)

    def test_duplicate_route(self):
        self.write(self.fw, self.bundle, gzip.compress(self.main + self.main))
        with self.assertRaises(ValueError):
            candidate.verify_spa(self.fw, self.source)

    def test_link_identity(self):
        self.write(self.fw, "bin/busybox", b"native")
        (self.fw / "sbin").mkdir()
        path = self.fw / "sbin/udhcpc"
        path.symlink_to("../bin/busybox")
        candidate.verify_links(self.fw, {"sbin/udhcpc": "../bin/busybox"})
        path.unlink()
        path.symlink_to("/bin/sh")
        with self.assertRaises(ValueError):
            candidate.verify_links(self.fw, {"sbin/udhcpc": "../bin/busybox"})

    def test_link_target_cannot_escape(self):
        self.write(self.root, "outside", b"not in firmware")
        (self.fw / "escape").symlink_to("../outside")
        with self.assertRaises(ValueError):
            candidate.verify_links(self.fw, {"escape": "../outside"})


if __name__ == "__main__":
    unittest.main()
