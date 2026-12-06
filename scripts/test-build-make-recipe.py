#!/usr/bin/env python3
"""Validate firmware recipe expansion and syntax without running the recipe."""
from pathlib import Path
import shlex
import subprocess

root = Path(__file__).resolve().parent.parent
# Mark prerequisites old so make only prints the selected target's commands.
# -n must never be removed; this test does not execute the firmware recipe.
output = subprocess.check_output([
    "make", "-n", "--no-print-directory", "-o", "check-build-gate",
    "-o", "test-md5-fix", "-o", "test-firmware", "firmware",
], cwd=root, text=True)
gate, recipe = output.split("\n", 1)
assert gate.endswith("scripts/check-build-gate.py CHECKLIST.md"), gate
args = shlex.split(recipe)
assert args[:4] == ["bash", "-o", "pipefail", "-c"] and len(args) == 5
body = args[4]
subprocess.run(["bash", "-n", "-c", body], check=True)
for variable in ("BUILD_CONTEXT_FILE", "BUILD_SOURCE_ARCHIVE", "BUILD_TOOLCHAIN_IMAGE_ID",
                 "BUILD_METADATA", "DEVSSH_AUTHORIZED_KEY_FILE", "BUILD_NO"):
    assert f'"${variable}"' in body, variable
assert body.index('scripts/build-context.py verify') < body.index('rm -rf rootfs tmp-ubi')
assert body.index('scripts/build-context.py verify') < body.index(
    'scripts/stamp-switch-build.sh stamp rootfs "$BUILD_NO" "$BUILD_METADATA"')
for variable in ("BUILD_TIMEOUT_RECEIPT", "BUILD_TIMEOUT_BINARY", "BUILD_TIMEOUT_SOURCE",
                 "BUILD_TIMEOUT_LICENSE", "BUILD_TIMEOUT_REPORT"):
    assert f'"${variable}"' in body, variable
assert 'scripts/package-timeout.py "$@"' in body
assert '--timeout-receipt "$BUILD_TIMEOUT_RECEIPT"' in body
assert body.index('timeout_artifact verify;') < body.index('rm -rf rootfs tmp-ubi')
assert body.index('timeout_artifact stage --rootfs rootfs;') < body.index('scripts/stamp-switch-build.sh stamp')
print("OK: firmware recipe dry-run preserves provenance and runtime artifact gates")
