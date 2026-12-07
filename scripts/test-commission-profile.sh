#!/bin/bash
# Test receipt integrity with synthetic files; never qualifies a real device.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh"
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/offload-boot.sh"
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/native-l3-boot.sh"
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/wan-led-bridge.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
data="$tmp/data/gateway-failover"; lib="$tmp/lib"; stock="$tmp/stock"
mkdir -p "$data" "$tmp/data/managed-switch" "$lib" "$stock"
while IFS= read -r path; do
    mkdir -p "$(dirname "$path")"
    printf 'fixture:%s\n' "$path" > "$path"
done < <(gf_commission_paths "$data" "$lib" "$stock")
token=$(gf_commission_digest "$data" "$lib" "$stock")
[[ "$token" =~ ^[a-f0-9]{64}$ ]]
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
sync() { :; }
receipt="$tmp/receipt"
gf_commission_receipt_write "$receipt" "$token"
[ "$(gf_commission_receipt_read "$receipt")" = "$token" ]
[ "$(stat -c %a "$receipt")" = 600 ]
gf_offload_boot_write "$data/offload-boot.conf" software-only
[ "$(gf_commission_digest "$data" "$lib" "$stock")" != "$token" ]
gf_offload_boot_write "$data/offload-boot.conf" stock
[ "$(gf_commission_digest "$data" "$lib" "$stock")" = "$token" ]
gf_native_l3_boot_write "$data/native-l3-boot.conf" l2-only
[ "$(gf_commission_digest "$data" "$lib" "$stock")" != "$token" ]
gf_native_l3_boot_write "$data/native-l3-boot.conf" stock
[ "$(gf_commission_digest "$data" "$lib" "$stock")" = "$token" ]
# WAN LED policy and platform.conf/board.conf changes MUST NOT invalidate commissioning!
printf 'enabled\n' > "$data/wan-led.conf"
[ "$(gf_commission_digest "$data" "$lib" "$stock")" = "$token" ]
rm "$data/wan-led.conf"
printf 'wan_ip=dhcp\n' > "$data/platform.conf"
[ "$(gf_commission_digest "$data" "$lib" "$stock")" = "$token" ]

for path in "$lib/rtl-ownership" "$lib/offload-policy.sh" "$lib/transaction-profile.sh" \
    "$stock/etc/init.d/phyport" "$stock/sbin/giga_lite" "$stock/sbin/jumbo_frame" \
    "$stock/sbin/switch_link_up" "$stock/sbin/switch_link_down" "$stock/sbin/portset" \
    "$stock/usr/sbin/port_flow_control" \
    "$stock/usr/bin/timeout" "$stock/etc/hotplug.d/iface/25-dnsproxy" "$stock/etc/hotplug.d/iface/99-set_vlanid" \
    "$stock/lib/netifd/proto/dhcp.sh" "$stock/lib/netifd/dhcp.script" "$stock/usr/share/udhcpc/default.script" \
    "$stock/lib/netifd/proto/dhcp6c.sh" "$stock/lib/netifd/dhcp6c.script" \
    "$stock/etc/rc.d/S90nf-shortcut" \
    "$stock/usr/sbin/monit" "$stock/etc/init.d/sysctl" \
    "$stock/usr/share/licenses/ax53-timeout/receipt.json"; do
    cp "$path" "$tmp/saved"
    printf 'changed\n' >> "$path"
    [ "$(gf_commission_digest "$data" "$lib" "$stock")" != "$token" ]
    rm "$path"
    reject gf_commission_digest "$data" "$lib" "$stock"
    ln -s "$tmp/saved" "$path"
    reject gf_commission_digest "$data" "$lib" "$stock"
    rm "$path"
    mv "$tmp/saved" "$path"
    [ "$(gf_commission_digest "$data" "$lib" "$stock")" = "$token" ]
done
printf '\n' >> "$receipt"
reject gf_commission_receipt_read "$receipt"
rm "$receipt"
ln -s "$tmp/missing" "$receipt"
reject gf_commission_receipt_write "$receipt" "$token"
reject gf_commission_receipt_read "$receipt"
echo 'OK: complete runtime commissioning digest and strict atomic receipts'
