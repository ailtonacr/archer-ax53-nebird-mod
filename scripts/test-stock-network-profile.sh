#!/bin/bash
# Execute the actual stock ARM awk under QEMU using only private files.
# No firmware compilation, network operations, HMAC or service execution.
set -eu
[ "$#" -eq 2 ] || { echo "usage: $0 QEMU_ARM STOCK_ROOTFS" >&2; exit 2; }
QEMU=$(realpath -e "$1")
STOCK=$(realpath -e "$2")
BB="$STOCK/bin/busybox"
[ -x "$QEMU" ] && [ -x "$BB" ] || exit 1
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/platform-l3.sh"
. "$LIB/control-profile.sh"
. "$LIB/process-lock.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk() { "$QEMU" -L "$STOCK" "$BB" awk "$@"; }
sha256sum "$QEMU" "$BB"
"$QEMU" -L "$STOCK" "$BB" | head -1
"$QEMU" -L "$STOCK" "$BB" ash -c 'set -o pipefail; f(){ local v=1; [ "$v" = 1 ]; }; f'
cat > "$tmp/board" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
firmware_sha256=0000000000000000000000000000000000000000000000000000000000000000
BOARD
gf_control_load "$tmp/board"
[ "$GF_CONTROL_IF" = eth1.99 ]
cat > "$tmp/base" <<'PROFILE'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
PROFILE
count=0
gf_l3_load "$tmp/base"
[ "$GF_WAN_NET" = 192.168.0.0/24 ]
gf_l3_profile_print > "$tmp/canonical"
cmp "$tmp/base" "$tmp/canonical"
gf_upstream_address_valid 192.168.0.21
count=$((count+1))
# Test all permitted address families and prefix boundaries using real
# numeric AWK conversions, including addresses above signed 32-bit max.
while read -r wan prefix gw primary net; do
    sed -e "s/^wan_ip=.*/wan_ip=$wan/" -e "s/^wan_prefix=.*/wan_prefix=$prefix/" \
        -e "s/^upstream_gateway=.*/upstream_gateway=$gw/" \
        -e "s/^primary_wan_observed=.*/primary_wan_observed=$primary/" "$tmp/base" > "$tmp/profile"
    gf_l3_load "$tmp/profile"
    [ "$GF_WAN_NET" = "$net" ] || { echo "wrong network: $GF_WAN_NET (expected $net)" >&2; exit 1; }
    if [ "$primary" != none ]; then gf_upstream_address_valid "$primary"; fi
    count=$((count+1))
done <<'CASES'
10.10.5.250 23 10.10.4.1 10.10.5.21 10.10.4.0/23
10.255.255.254 8 10.0.0.1 10.10.0.1 10.0.0.0/8
172.16.15.254 20 172.16.0.1 172.16.7.8 172.16.0.0/20
192.168.200.250 24 192.168.200.1 192.168.200.21 192.168.200.0/24
192.168.200.254 30 192.168.200.253 none 192.168.200.252/30
CASES
for field in 'wan_ip=192.168.0.255' 'wan_ip=192.168.0.0' 'wan_prefix=31' 'wan_prefix=024' 'upstream_gateway=192.168.1.1' 'dhcp_end=172.24.0.100' 'primary_wan_observed=192.168.0.250' 'dns1=172.24.0.53'; do
    sed "s/^${field%%=*}=.*/$field/" "$tmp/base" > "$tmp/profile"
    if gf_l3_load "$tmp/profile"; then echo "stock awk accepted $field" >&2; exit 1; fi
    count=$((count+1))
done
printf 'OK: %s stock ARM AWK profile cases; stock ash pipefail/local; no hardware mutation\n' "$count"
# Test exact stock file/lock operations with private fixtures, never /var/run.
bb() { "$QEMU" -L "$STOCK" "$BB" "$@"; }
stock_flock() { "$QEMU" -L "$STOCK" "$STOCK/usr/bin/flock" "$@"; }
umask 077
d=$(bb mktemp -d "$tmp/runtime.XXXXXX")
[ -d "$d" ]
f=$(bb mktemp "$d/profile.XXXXXX")
[ -f "$f" ]
printf '%s\n' test > "$f"
bb cp "$f" "$d/snapshot"
bb cmp -s "$f" "$d/snapshot"
printf '%s\n' changed >> "$d/snapshot"
if bb cmp -s "$f" "$d/snapshot"; then exit 1; fi
bb mv "$f" "$d/profile"
[ ! -e "$f" ] && [ -f "$d/profile" ]
bb sync
: > "$d/lock"
exec 9<>"$d/lock"
stock_flock -n -x 9
exec 8<>"$d/lock"
if stock_flock -n -x 8; then echo 'stock flock allowed a second owner' >&2; exit 1; fi
stock_flock -u 9
stock_flock -n -x 8
stock_flock -u 8
exec 8>&- 9>&-
[ ! -s "$d/lock" ]
# Stock's BusyBox `lock` helper and the custom reader's `/usr/bin/flock`
# must contend on the same inode. Initializing while the writer lives must
# neither truncate nor replace that inode.
native="$d/native-lock"
: > "$native"
exec 7<>"$native"
bb lock "$native"
native_inode=$(ls -i "$native" | awk '{print $1}')
gf_native_switch_lock_init "$native"
[ "$(ls -i "$native" | awk '{print $1}')" = "$native_inode" ]
if stock_flock -n -x 7; then
    echo 'reader flock bypassed live stock lock writer' >&2
    exit 1
fi
bb lock -u "$native"
stock_flock -n -x 7
stock_flock -u 7
exec 7>&-
rm -f "$native"
sha256sum "$STOCK/usr/bin/flock"
echo 'OK: stock ARM mktemp, cp, cmp, mv, lock/flock interop, and live-inode preservation'
