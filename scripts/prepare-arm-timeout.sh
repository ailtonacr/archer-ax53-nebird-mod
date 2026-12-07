#!/bin/bash
# Build ONLY the GNU coreutils timeout dependency, not the firmware.
# Run in a private, pre-provisioned, offline cross-toolchain environment.
# The resulting executable is NOT qualified until the ARM contract test passes.
set -euo pipefail
umask 077
export LC_ALL=C
usage() {
    echo "usage: $0 COREUTILS_TAR TRUSTED_SHA256 VERSION NEW_OUTPUT_DIR [JOBS]" >&2
    exit 2
}
[ "$#" -eq 4 ] || [ "$#" -eq 5 ] || usage
archive=$(realpath -e "$1")
expected=$2 version=$3 output=$4 jobs=${5:-2}
[[ "$expected" =~ ^[a-f0-9]{64}$ ]] || usage
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || usage
[[ "$jobs" =~ ^[1-9][0-9]?$ ]] && [ "$jobs" -le 8 ] || usage
[ -f "$archive" ] || usage
actual=$(sha256sum "$archive"); [ "${actual%% *}" = "$expected" ] || { echo "source digest mismatch" >&2; exit 1; }
for tool in arm-linux-gnueabi-gcc arm-linux-gnueabi-strip gcc make python3 tar file sha256sum; do
    command -v "$tool" >/dev/null || { echo "missing cross-toolchain tool: $tool" >&2; exit 1; }
done
[ "$(arm-linux-gnueabi-gcc -dumpmachine)" = arm-linux-gnueabi ] || exit 1
output=$(realpath -m "$output")
mkdir -m 700 "$output"
mkdir -m 700 "$output/source" "$output/build"
# Source extraction is independently testable without invoking a compiler.
root=$(cd "$(dirname "$0")/.." && pwd)
python3 "$root/scripts/extract-timeout-source.py" "$archive" "$output/source" "$version" "$expected"
src="$output/source/coreutils-$version"
test -f "$src/COPYING" && test -f "$src/configure" || exit 1
# Avoid inheriting arbitrary host configuration or using native libraries.
(
    cd "$output/build"
    {
        printf 'source_sha256=%s\nversion=%s\n' "$expected" "$version"
        arm-linux-gnueabi-gcc --version
        arm-linux-gnueabi-gcc -print-sysroot
        gcc --version
        make --version
        printf '%s\n' 'flags=-O2 -march=armv7-a -mfloat-abi=soft; LDFLAGS=-static'
        env -u PKG_CONFIG_PATH -u PKG_CONFIG_LIBDIR -u LD_LIBRARY_PATH -u CPATH -u LIBRARY_PATH \
            CONFIG_SITE=/dev/null FORCE_UNSAFE_CONFIGURE=1 \
            CC=arm-linux-gnueabi-gcc CFLAGS='-O2 -march=armv7-a -mfloat-abi=soft' LDFLAGS=-static \
            "$src/configure" --build="$(gcc -dumpmachine)" --host=arm-linux-gnueabi \
                --disable-nls --without-openssl
        # Automake's direct program target does not depend on BUILT_SOURCES.
        # Generate the Gnulib wrapper headers before compiling any objects.
        # Keep the release Makefile intact and do not build other programs.
        printf '%s\n' '.PHONY: ax53-timeout-prerequisites' \
            'ax53-timeout-prerequisites: $(BUILT_SOURCES)' > "$output/timeout-prerequisites.mk"
        make -j"$jobs" -f Makefile -f "$output/timeout-prerequisites.mk" ax53-timeout-prerequisites
        test -s lib/string.h && test -s lib/stdlib.h && test -s lib/unistd.h
        make -j"$jobs" src/timeout
        arm-linux-gnueabi-strip src/timeout
        install -m 0755 src/timeout "$output/timeout.armv7"
        cp "$src/COPYING" "$output/COPYING"
        file "$output/timeout.armv7"
        sha256sum "$output/timeout.armv7" "$output/COPYING"
    } > "$output/toolchain.log" 2>&1
)
python3 - "$root/scripts/package-timeout.py" "$output/timeout.armv7" <<'PY'
import importlib.util
import sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("package_timeout", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.validate_elf(Path(sys.argv[2]))
print("Static ARM EABI5 ELF validated; execution not yet qualified.")
PY
printf '%s\n' 'No firmware built. Preserve the exact original source archive, COPYING and toolchain.log.'
printf '%s\n' 'Next: execute test-timeout-contract.sh with the binary on isolated ARM, then record its receipt.'
