#!/bin/sh
# Generate the two native GF binaries only, never firmware.
set -eu
cd "$(dirname "$0")/.."
arm=mods/020-managed-switch-files/usr/lib/gateway-failover/gf-health
x86=openwrt/gateway-failover/gf-health-x86_64
arm-linux-gnueabi-gcc -std=c11 -Wall -Wextra -Werror -Os -march=armv7-a -mfloat-abi=soft -static -s src/gf-health.c -o "$arm"
gcc -std=c11 -Wall -Wextra -Werror -Os -static -s src/gf-health.c -o "$x86"
sha256sum src/gf-health.c "$arm" "$x86" > openwrt/gateway-failover/gf-health.sha256
