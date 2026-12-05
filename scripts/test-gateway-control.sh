#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/control-profile.sh"
. "$LIB/control-contract.sh"
. "$LIB/health-auth.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gf_hmac_selftest
umask 077
printf '%s\n' '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f' > "$tmp/key"
nonce=00112233445566778899aabbccddeeff
mac=$(gf_hmac "$tmp/key" "GF1 response $nonce healthy")
[ "$(gf_health_reply "GF1 $nonce healthy $mac" "$nonce" "$tmp/key")" = healthy ]
if gf_health_reply "GF1 $nonce upstream-down $mac" "$nonce" "$tmp/key"; then exit 1; fi
if gf_health_reply "GF1 $nonce healthy $mac" 00000000000000000000000000000000 "$tmp/key"; then exit 1; fi
if gf_health_reply "$(printf 'GF1 %s\nhealthy %s' "$nonce" "$mac")" "$nonce" "$tmp/key"; then exit 1; fi
chmod 644 "$tmp/key"
if gf_health_key_ok "$tmp/key"; then exit 1; fi
cat > "$tmp/profile" <<'PROFILE'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
firmware_sha256=0000000000000000000000000000000000000000000000000000000000000000
PROFILE
gf_control_load "$tmp/profile"
[ "$GF_CONTROL_VID" = 99 ] && [ "$GF_CONTROL_IF" = eth1.99 ]
gf_control_manifest > "$tmp/manifest"
grep -qx 'member_mask=65538' "$tmp/manifest"
grep -qx 'forwarding=deny' "$tmp/manifest"
cat > "$tmp/filter" <<'FILTER'
-N AX53CTRL_IN
-N AX53CTRL_FWD
-A INPUT -i eth1.99 -j AX53CTRL_IN
-A FORWARD -i eth1.99 -j AX53CTRL_FWD
-A FORWARD -o eth1.99 -j AX53CTRL_FWD
-A AX53CTRL_IN -s 192.168.250.2/32 -m state --state RELATED,ESTABLISHED -j ACCEPT
-A AX53CTRL_IN -j DROP
-A AX53CTRL_FWD -j DROP
FILTER
gf_ipt() { [ "$*" = "-t filter -S" ] && cat "$tmp/filter"; }
gf_control_firewall_verify
gf_control_partial_owned
cp "$tmp/filter" "$tmp/filter.good"
sed '/^-A AX53CTRL_IN -j DROP/d' "$tmp/filter.good" > "$tmp/filter"
gf_control_partial_owned
printf '%s\n' '-A AX53CTRL_IN -j ACCEPT' >> "$tmp/filter"
if gf_control_partial_owned; then exit 1; fi
cp "$tmp/filter.good" "$tmp/filter"
sed '/^-A AX53CTRL_FWD/d' "$tmp/filter.good" > "$tmp/filter"
if gf_control_firewall_verify; then exit 1; fi
cp "$tmp/filter.good" "$tmp/filter"
{ printf '%s\n' '-A INPUT -j ACCEPT'; cat "$tmp/filter.good"; } > "$tmp/filter"
if gf_control_firewall_verify; then exit 1; fi
{ printf '%s\n' '-A INPUT -j AX53GF_IN' '-A FORWARD -j AX53GF_FWD' '-A AX53GF_IN -j ACCEPT' '-A AX53GF_FWD -j ACCEPT'; cat "$tmp/filter.good"; } > "$tmp/filter"
if gf_control_firewall_verify; then exit 1; fi
cp "$tmp/filter.good" "$tmp/filter"
# Correct control hooks remain first even while fallback chains exist.
printf '%s\n' '-A INPUT -j AX53GF_IN' '-A FORWARD -j AX53GF_FWD' '-A AX53GF_IN -j DROP' '-A AX53GF_FWD -j DROP' >> "$tmp/filter"
gf_control_firewall_verify
cp "$tmp/filter.good" "$tmp/filter"
gf_ip() {
    case "$*" in
        '-4 addr show dev eth1.99') printf '%s\n' 'inet 192.168.250.1/30 scope global eth1.99';;
        '-6 addr show dev eth1.99') printf '%s' "${MOCK_V6:-}";;
        *) return 1;;
    esac
}
gf_control_addresses_verify
# Test conflict detection against synthetic route tables, not live routes.
gf_ip() { [ "$*" = "-4 route show table all" ] && printf '%s\n' "$MOCK_ROUTES"; }
MOCK_ROUTES='default via 192.168.0.1 dev eth1.4094
172.24.0.0/24 dev br-lan'
gf_control_route_available
MOCK_ROUTES='192.168.250.0/24 dev eth1'
if gf_control_route_available; then exit 1; fi
MOCK_ROUTES='local 192.168.250.2 dev lo'
if gf_control_route_available; then exit 1; fi
MOCK_ROUTES='local 192.168.250.1 dev lo'
if gf_control_route_available; then exit 1; fi
gf_ip() {
    case "$*" in
        '-4 addr show dev eth1.99') printf '%s\n' 'inet 192.168.250.1/30 scope global eth1.99';;
        '-6 addr show dev eth1.99') printf '%s' "${MOCK_V6:-}";;
        *) return 1;;
    esac
}
MOCK_V6='inet6 fe80::1/64 scope link'
if gf_control_addresses_verify; then exit 1; fi
unset MOCK_V6
sh "$ROOT/openwrt/gateway-failover/control-uci.sh" "$tmp/profile" eth0 > "$tmp/uci"
grep -Fq "option ipaddr '192.168.250.2'" "$tmp/uci"
grep -Fq "option src_ip '192.168.250.1'" "$tmp/uci"
if sh "$ROOT/openwrt/gateway-failover/control-uci.sh" "$tmp/profile" "invalid name"; then exit 1; fi
printf '%s\n' control_vid=2 >> "$tmp/profile"
if gf_control_load "$tmp/profile"; then exit 1; fi
cat > "$tmp/primary" <<'TABLE'
VID MEMBER UNTAG
4094 3 1
2 65566 28
99 65538 0
PORT PVID INGRESS ACCEPT
0 4094 1 all
1 2 1 tagged
2 2 1 all
3 2 1 all
4 2 1 all
16 2 1 tagged
TABLE
check() { awk -v control=99 -v mode="$1" -f "$LIB/rtl-readback.awk" "$2"; }
check primary "$tmp/primary"
# Sparse snapshots cannot be used as live complete-table qualification.
if awk -v require_full=1 -v control=99 -v mode=primary -f "$LIB/rtl-readback.awk" "$tmp/primary"; then exit 1; fi
awk '/^PORT PVID/{for(i=1;i<=4094;i++)if(i!=2&&i!=99&&i!=4094)print i,0,0}{print}' "$tmp/primary" > "$tmp/full"
awk -v require_full=1 -v control=99 -v mode=primary -f "$LIB/rtl-readback.awk" "$tmp/full"
sed 's/^100 0 0$/100 2 0/' "$tmp/full" > "$tmp/full-bad"
if awk -v require_full=1 -v control=99 -v mode=primary -f "$LIB/rtl-readback.awk" "$tmp/full-bad"; then exit 1; fi

sed -e 's/^2 65566 /2 65564 /' -e 's/^1 2 1 /1 99 1 /' "$tmp/primary" > "$tmp/wan"
check wan-test "$tmp/wan"
sed 's/^4094 3 /4094 1 /' "$tmp/wan" > "$tmp/fenced"
check fenced "$tmp/fenced"
sed 's/^4094 1 /4094 65537 /' "$tmp/fenced" > "$tmp/fallback"
check fallback "$tmp/fallback"
sed 's/^4094 3 /4094 1 /' "$tmp/primary" > "$tmp/wan-fenced"
check wan-fenced "$tmp/wan-fenced"
sed 's/^2 65566 /2 65564 /' "$tmp/wan-fenced" > "$tmp/lan-fenced"
check lan-fenced "$tmp/lan-fenced"
sed 's/^1 99 1 /1 2 1 /' "$tmp/wan" > "$tmp/wan-test-pvid"
check wan-test-pvid "$tmp/wan-test-pvid"
if check fallback "$tmp/lan-fenced"; then exit 1; fi
if check primary "$tmp/wan-test-pvid"; then exit 1; fi
for bad in '2 65566 29' '2 65564 28' '2 65566 28
100 2 0'; do
    BAD="$bad" awk '/^2 65566 /{print ENVIRON["BAD"];next}{print}' "$tmp/primary" > "$tmp/bad"
    if check primary "$tmp/bad"; then exit 1; fi
done
sed 's/^1 2 1 /1 2 0 /' "$tmp/primary" > "$tmp/bad"
if check primary "$tmp/bad"; then exit 1; fi
mkdir "$tmp/stage"
sh "$ROOT/openwrt/gateway-failover/install-files.sh" "$tmp/stage"
test -x "$tmp/stage/usr/lib/ax53-gateway-control/www/cgi-bin/health"
test -x "$tmp/stage/etc/init.d/ax53-gateway-control"
echo "OK: control profile, HMAC challenge, strict synthetic readback and OpenWrt staging"
