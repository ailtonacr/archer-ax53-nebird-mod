#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/platform-l3.sh"
. "$LIB/primary-probe.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/routes"
printf '%s\n' '0: from all lookup local' '32766: from all lookup main' > "$tmp/rules"
remove() { awk -v line="$2" '$0!=line' "$1" > "$1.new" && mv "$1.new" "$1"; }
gf_ip() {
    printf '%s\n' "$*" >> "$tmp/calls"
    case "$*" in
        '-4 route show table 204') cat "$tmp/routes";;
        '-4 rule show') cat "$tmp/rules";;
        '-4 route add 1.1.1.1/32 via 172.24.0.1 dev br-lan table 204') echo '1.1.1.1 via 172.24.0.1 dev br-lan' >> "$tmp/routes";;
        '-4 route add 8.8.8.8/32 via 172.24.0.1 dev br-lan table 204') echo '8.8.8.8 via 172.24.0.1 dev br-lan' >> "$tmp/routes";;
        '-4 rule add priority 10305 from 172.24.0.2/32 to 1.1.1.1/32 lookup 204') echo '10305: from 172.24.0.2 to 1.1.1.1 lookup 204' >> "$tmp/rules";;
        '-4 rule add priority 10306 from 172.24.0.2/32 to 8.8.8.8/32 lookup 204') echo '10306: from 172.24.0.2 to 8.8.8.8 lookup 204' >> "$tmp/rules";;
        '-4 route del 1.1.1.1/32 via 172.24.0.1 dev br-lan table 204') remove "$tmp/routes" '1.1.1.1 via 172.24.0.1 dev br-lan';;
        '-4 route del 8.8.8.8/32 via 172.24.0.1 dev br-lan table 204') remove "$tmp/routes" '8.8.8.8 via 172.24.0.1 dev br-lan';;
        '-4 rule del priority 10305 from 172.24.0.2/32 to 1.1.1.1/32 lookup 204') remove "$tmp/rules" '10305: from 172.24.0.2 to 1.1.1.1 lookup 204';;
        '-4 rule del priority 10306 from 172.24.0.2/32 to 8.8.8.8/32 lookup 204') remove "$tmp/rules" '10306: from 172.24.0.2 to 8.8.8.8 lookup 204';;
        *) echo "unexpected mock command" >&2; return 99;;
    esac
}
gf_probe_available
gf_probe_install
gf_probe_verify
if gf_probe_install; then exit 1; fi
echo '10307: from all lookup 204' >> "$tmp/rules"
if gf_probe_remove; then exit 1; fi
remove "$tmp/rules" '10307: from all lookup 204'
echo 'default via 172.24.0.1 dev br-lan' >> "$tmp/routes"
if gf_probe_remove; then exit 1; fi
remove "$tmp/routes" 'default via 172.24.0.1 dev br-lan'
gf_probe_remove
gf_probe_available
# Interrupted installation: only a known route and one rule exist.
gf_ip -4 route add 1.1.1.1/32 via 172.24.0.1 dev br-lan table 204
gf_ip -4 rule add priority 10305 from 172.24.0.2/32 to 1.1.1.1/32 lookup 204
gf_probe_partial_owned
if gf_probe_verify; then exit 1; fi
gf_probe_restore
gf_probe_verify
gf_probe_restore
gf_probe_remove
gf_probe_remove
if grep -E 'flush|route add default|route del default' "$tmp/calls"; then exit 1; fi
echo 'OK: primary probe routes isolated to management source and two destinations; partial recovery and foreign-resource refusal'
