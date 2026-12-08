#!/bin/bash
# Independent, offline re-extraction check for the frozen Build14 candidate.
# Run inside the pinned toolchain container with read-only /inputs and /results
# mounts and a new writable VERIFY_ROOT. It never flashes or modifies a router.
set -euo pipefail
: "${VERIFY_ROOT:?set VERIFY_ROOT to a new empty directory}"
: "${INPUTS:?mount frozen inputs at /inputs}"
: "${RESULTS:?mount candidate output at /results}"
[ ! -e "$VERIFY_ROOT" ] && [ ! -L "$VERIFY_ROOT" ] || {
    echo "VERIFY_ROOT must not already exist" >&2; exit 2;
}
mkdir -m 700 -p "$VERIFY_ROOT/context" "$VERIFY_ROOT/image" "$VERIFY_ROOT/stock"
archive="$INPUTS/source.tar"
stock="$INPUTS/stock"
firmware="$RESULTS/Archer-AX53-Failover-final.bin"
image_id=sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7
commit=ca2ab5320f131f4e6bc6820ac9821926c7a0f8ab

# First bind the frozen manifest/context to the exact input bytes.
tar -xf "$archive" -C "$VERIFY_ROOT/context"
printf '14\n' > "$VERIFY_ROOT/context/BUILD"
python3 "$VERIFY_ROOT/context/scripts/build-context.py" verify \
    --context "$INPUTS/context.json" --archive "$archive" --stock "$stock" \
    --public-key "$INPUTS/public_key" --timeout-receipt "$INPUTS/timeout_receipt" \
    --image-id "$image_id" --build-number 14 --workspace "$VERIFY_ROOT/context"

# Extract the same source archive independently into separate image and stock
# workspaces, then run the repository's UBI unpacker against both binary files.
tar -xf "$archive" -C "$VERIFY_ROOT/image"
tar -xf "$archive" -C "$VERIFY_ROOT/stock"
(
    cd "$VERIFY_ROOT/image"
    bash 01-unpack-ubi.sh "$firmware"
)
(
    cd "$VERIFY_ROOT/stock"
    bash 01-unpack-ubi.sh "$stock"
)
fw_root="$VERIFY_ROOT/image/rootfs"
stock_root="$VERIFY_ROOT/stock/rootfs"
fw_layout="$VERIFY_ROOT/image/tmp-ubi/ubi_layout.env"
stock_layout="$VERIFY_ROOT/stock/tmp-ubi/ubi_layout.env"
# shellcheck disable=SC1090
. "$stock_layout"
stock_leb=$LEB_SIZE stock_kernel_pebs=$KERNEL_PEBS stock_part=$PARTITION_SIZE_BYTES
# shellcheck disable=SC1090
. "$fw_layout"
fw_ubi_size=$(cat "$VERIFY_ROOT/image/tmp-ubi/stock_ubi_size.txt")
[ "$LEB_SIZE" = "$stock_leb" ] && [ "$KERNEL_PEBS" = "$stock_kernel_pebs" ]
[ "$PARTITION_SIZE_BYTES" = "$stock_part" ] && [ "$fw_ubi_size" -le "$PARTITION_SIZE_BYTES" ]

size=$(stat -c %s "$firmware")
sha=$(sha256sum "$firmware" | awk '{print $1}')
header=$(dd if="$firmware" bs=1 skip=28 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
[ "$size" -gt 30000000 ] && [ "$header" = 5072 ]
fw_kernel=$(find "$VERIFY_ROOT/image/tmp-ubi" -name '*kernel.ubifs' -print -quit)
stock_kernel=$(find "$VERIFY_ROOT/stock/tmp-ubi" -name '*kernel.ubifs' -print -quit)
[ -n "$fw_kernel" ] && [ -n "$stock_kernel" ]
cmp -s "$fw_kernel" "$stock_kernel"
fw_qca=$(find "$fw_root/lib/modules" -name qca-ssdk.ko -print -quit)
stock_qca=$(find "$stock_root/lib/modules" -name qca-ssdk.ko -print -quit)
[ -n "$fw_qca" ] && [ -n "$stock_qca" ] && cmp -s "$fw_qca" "$stock_qca"
qca_sha=$(sha256sum "$fw_qca" | awk '{print $1}')
[ "$qca_sha" = f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428 ]

grep -Fxq 'soft_ver:1.7.1-switch mod Build 14' "$fw_root/etc/partition_config/soft-version"
grep -Fxq 'build=14' "$fw_root/etc/managed-switch-build"
grep -Fxq "git_commit=$commit" "$fw_root/etc/managed-switch-build"
grep -Fxq 'git_branch=feat/managed-switch-router-on-a-stick' "$fw_root/etc/managed-switch-build"
[ "$(sha256sum "$fw_root/usr/bin/timeout" | awk '{print $1}')" = \
    838e749d11245b8623b25ba468dcd95262e63cb86b34a6dce83b98128c551337 ]
cmp -s "$fw_root/usr/share/licenses/ax53-timeout/receipt.json" "$INPUTS/timeout_receipt"
cmp -s "$fw_root/usr/share/licenses/ax53-timeout/COPYING" "$INPUTS/timeout_license"
cmp -s "$fw_root/etc/dropbear/authorized_keys" "$INPUTS/public_key"

# Verify the package copied the reviewed source files byte-for-byte.
for f in \
    usr/lib/gateway-failover/platform-l3.sh \
    usr/lib/gateway-failover/wan-dhcp.script \
    usr/lib/gateway-failover/health-auth.sh \
    usr/lib/gateway-failover/board-qualification \
    usr/lib/gateway-failover/commission-profile.sh \
    usr/sbin/ax53-failover; do
    cmp -s "$fw_root/$f" "$VERIFY_ROOT/image/mods/020-managed-switch-files/$f"
done
[ -x "$fw_root/usr/lib/gateway-failover/wan-dhcp.script" ]
grep -Fq ax53-openwrt-v1 "$fw_root/usr/lib/gateway-failover/health-auth.sh"
grep -Fxq '::respawn:/usr/sbin/ax53-failover supervise' "$fw_root/etc/inittab"
grep -Fxq 'mode=disabled' "$fw_root/etc/gateway-failover/default.conf"
grep -Fxq 'auto_return=0' "$fw_root/etc/gateway-failover/default.conf"
grep -Fxq 'enabled=0' "$fw_root/etc/managed-switch/default.conf"
[ ! -e "$fw_root/etc/gateway-failover/board.conf" ]
[ ! -e "$fw_root/etc/gateway-failover/control.key" ]

printf 'FW_SIZE=%s\nFW_SHA256=%s\nHEADER_OFFSET_28=%s\n' "$size" "$sha" "$header"
printf 'UBI_BYTES=%s\nUBI_PARTITION_BYTES=%s\n' "$fw_ubi_size" "$PARTITION_SIZE_BYTES"
printf 'STOCK_KERNEL_SHA256=%s\nQCA_SSDK_SHA256=%s\n' \
    "$(sha256sum "$fw_kernel" | awk '{print $1}')" "$qca_sha"
echo BUILD14_INDEPENDENT_VERIFY_PASS
