#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/control-profile.sh"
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
sed -e 's/^2 65566 /2 65564 /' -e 's/^1 2 1 /1 99 1 /' "$tmp/primary" > "$tmp/wan"
check wan-test "$tmp/wan"
sed 's/^4094 3 /4094 1 /' "$tmp/wan" > "$tmp/fenced"
check fenced "$tmp/fenced"
sed 's/^4094 1 /4094 65537 /' "$tmp/fenced" > "$tmp/fallback"
check fallback "$tmp/fallback"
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
