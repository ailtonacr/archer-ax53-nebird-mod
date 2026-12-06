#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
parse() { awk -v kind="$1" -v id="$2" -f "$LIB/rtl-getter.awk"; }
delta() { awk -f "$LIB/rtl-log-delta.awk" "$1" "$2"; }
cat > "$tmp/vlan" <<'DATA'
[  123.123456] mbr=0x1001e
[  123.123457] untag=0x1c
[  123.123458] fid_msti=0
[  123.123459] envlanpol=0
[  123.123460] ivl_en=1
[  123.123461] meteridx=0
[  123.123462] vbpen=0
[  123.123463] vbpri=0
DATA
[ "$(parse vlan 2 < "$tmp/vlan")" = 'vlan 2 member=65566 untag=28' ]
# Real Build 2 stock printk uses bare %x for the two masks.
cat > "$tmp/vlan-stock" <<'DATA'
[ 2925.950490] mbr=1001e
[ 2925.950512] untag=1c
[ 2925.951765] fid_msti=0
[ 2925.954366] envlanpol=47776
[ 2925.956216] ivl_en=1
[ 2925.958860] meteridx=36674
[ 2925.961315] vbpen=47856
[ 2925.963823] vbpri=36674
DATA
[ "$(parse vlan 2 < "$tmp/vlan-stock")" = 'vlan 2 member=65566 untag=28' ]
# A bare mask is hexadecimal, never decimal: 10 means 0x10.
{ printf '%s\n' 'mbr=10' 'untag=0'; sed -n '3,8p' "$tmp/vlan-stock"; } > "$tmp/vlan-hex"
[ "$(parse vlan 1 < "$tmp/vlan-hex")" = 'vlan 1 member=16 untag=0' ]
[ "$(printf '%s\n' 'pvid=2 priority=0' | parse pvid 1)" = 'pvid 1 vid=2 priority=0' ]
[ "$(printf '%s\n' 'type=1' | parse ptype 16)" = 'ptype 16 raw=1' ]
[ "$(printf '%s\n' 'portid:1, port_mask:0x10002' | parse isolation 1)" = 'isolation 1 mask=65538' ]
if printf '%s\n' 'portid:0, port_mask:0x10002' | parse isolation 1; then exit 1; fi
if printf '%s\n' 'pvid=4095 priority=0' | parse pvid 1; then exit 1; fi
if printf '%s\n' 'type=3' | parse ptype 1; then exit 1; fi
if printf '%s\n' 'type=1' 'type=1' | parse ptype 1; then exit 1; fi
if sed 's/untag=0x1c/untag=0x1/' "$tmp/vlan" | parse vlan 2; then exit 1; fi
if sed '/fid_msti=/d' "$tmp/vlan" | parse vlan 2; then exit 1; fi
if sed 's/fid_msti=0/envlanpol=0/' "$tmp/vlan" | parse vlan 2; then exit 1; fi
if printf '%s\n' 'get vlan 2 failed...ret=-1' | parse vlan 2; then exit 1; fi
printf '%s\n' '[  120.000000] previous boot line' > "$tmp/before"
cat "$tmp/before" "$tmp/vlan" > "$tmp/after"
delta "$tmp/before" "$tmp/after" > "$tmp/delta"
cmp -s "$tmp/vlan" "$tmp/delta"
if delta "$tmp/before" "$tmp/before"; then exit 1; fi
if delta "$tmp/before" "$tmp/vlan"; then exit 1; fi
printf '%s\n' '[  123.123464] unrelated message' >> "$tmp/after"
if delta "$tmp/before" "$tmp/after"; then exit 1; fi
# Even with a short delta, unexpected kernel lines reject parsing.
{ cat "$tmp/before"; printf '%s\n' 'type=1' 'unrelated message'; } > "$tmp/after"
delta "$tmp/before" "$tmp/after" > "$tmp/delta"
if parse ptype 1 < "$tmp/delta"; then exit 1; fi
# Neither the probe nor its diagnostic output is a qualification path.
# Never run the probe against /proc in a test environment.
grep -Fq 'qualification=INCOMPLETE' "$LIB/rtl-getter-probe"
# The operational contract no longer requires a full audit per probe,
# but production readback must still fail until ownership is qualified.
if sh "$LIB/rtl-readback" primary 99 > "$tmp/qualification" 2> "$tmp/error"; then exit 1; fi
[ ! -s "$tmp/qualification" ] && grep -Fq 'exclusive switch ownership' "$tmp/error"
echo 'OK: source-derived getter grammar and conservative log correlation (synthetic fixtures)'
