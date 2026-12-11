#!/bin/sh
# Unit fixture: model the native readers, never touch host network state.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
GF_RUN="$tmp/run"
GF_WAN_MODE=dhcp
GF_CLOCK_FILE="$tmp/clock"
mkdir -p "$GF_RUN/dhcp-events"
printf '1.00 0.00\n' > "$GF_CLOCK_FILE"
gf_l3_wan_dhcp_identity() { [ -f "$tmp/client" ] && printf '111 222\n'; }
gf_ip() {
    case "$*" in
        '-4 addr show dev eth1.4094') cat "$tmp/wan";;
        '-4 rule show') cat "$tmp/rules";;
        '-4 route show table 203') cat "$tmp/routes";;
        *) return 99;;
    esac
}
state() {
    result=$(gf_wan_runtime_state)
    [ "$result" = "$1" ] || { echo "expected $1, got $result" >&2; exit 1; }
}
: > "$tmp/wan"; : > "$tmp/routes"
printf '0: from all lookup local\n32766: from all lookup main\n32767: from all lookup default\n' > "$tmp/rules"
state client-lost
: > "$tmp/client"
state acquiring
printf '10303: from 172.24.0.0/24 lookup 203\n' >> "$tmp/rules"
state unleased-kernel-drift
printf '172.24.0.0/24 dev br-lan scope link\n' > "$tmp/routes"
state acquiring
gf_wan_applied_save 192.168.0.90 24 192.168.0.1 "" 120
state lease-kernel-drift
printf 'inet 192.168.0.90/24 scope global eth1.4094\n' > "$tmp/wan"
printf '10304: from 192.168.0.90/32 lookup 203\n' >> "$tmp/rules"
printf '%s\n' '192.168.0.0/24 dev eth1.4094 scope link' 'default via 192.168.0.1 dev eth1.4094' >> "$tmp/routes"
state leased
: > "$GF_RUN/wan.lease"
state legacy-lease-record
rm "$GF_RUN/wan.lease"
: > "$GF_RUN/dhcp-events/ev-00000001"
state corrupt-queue
printf '1\n' > "$GF_RUN/dhcp-events/.seq"
state events
rm "$GF_RUN/dhcp-events/ev-00000001"
printf 'bad\n' > "$GF_RUN/dhcp-events/.seq"
state corrupt-queue
rm "$GF_RUN/dhcp-events/.seq"
ln -s "$tmp/clock" "$GF_RUN/dhcp-events/.seq"
state invalid-queue
if gf_wan_queue_reset; then echo 'unsafe reset accepted' >&2; exit 1; fi
[ -L "$GF_RUN/dhcp-events/.seq" ]
rm "$GF_RUN/dhcp-events/.seq"
printf 'bad\n' > "$GF_RUN/dhcp-events/.seq"
gf_wan_queue_reset
[ ! -e "$GF_RUN/dhcp-events/.seq" ]
state leased
: > "$GF_RUN/wan.reconcile"
state reconcile
rm "$GF_RUN/wan.reconcile"
printf '120.00 0.00\n' > "$GF_CLOCK_FILE"
state lease-invalid
# A valid-looking receipt from another renewal must not clear the marker.
printf '1.00 0.00\n' > "$GF_CLOCK_FILE"
gf_wan_applied_matches 192.168.0.90 24 192.168.0.1 "" 120
for field in ip prefix gateway dns deadline; do
    (
        ip=192.168.0.90 prefix=24 gateway=192.168.0.1 dns="" deadline=120
        case "$field" in
            ip) ip=192.168.0.91;;
            prefix) prefix=25;;
            gateway) gateway=192.168.0.2;;
            dns) dns=1.1.1.1;;
            deadline) deadline=121;;
        esac
        if gf_wan_applied_matches "$ip" "$prefix" "$gateway" "$dns" "$deadline"; then
            echo "mismatched $field acknowledged" >&2; exit 1
        fi
    )
done
(
    gf_wan_applied_save() { :; }
    if gf_wan_refresh_expiry 192.168.0.90 24 192.168.0.1 "" 121; then
        echo 'stale receipt acknowledged' >&2; exit 1
    fi
    [ -f "$GF_RUN/wan.reconcile" ]
)
rm "$GF_RUN/wan.reconcile"
(
    # Simulate native commands claiming success but leaving the address.
    gf_rule_remove_owned() { :; }
    gf_table_clear_owned() { :; }
    gf_wan_addrs_clear_owned() { :; }
    gf_ip() {
        case "$*" in
            '-4 rule show') printf '%s\n' '0: from all lookup local' '32766: from all lookup main' '32767: from all lookup default';;
            '-4 route show table 203') :;;
            '-4 addr show dev eth1.4094') printf '%s\n' 'inet 192.168.0.90/24 scope global eth1.4094';;
            *) return 99;;
        esac
    }
    if gf_wan_deconfig_apply; then echo 'stale address accepted' >&2; exit 1; fi
    [ -f "$GF_RUN/wan.reconcile" ] && [ -f "$GF_RUN/wan.applied" ]
)
rm "$GF_RUN/wan.reconcile"
# Pure queue generation fixtures. Publisher and reader share the parser.
q="$GF_RUN/dhcp-events"
[ "$(gf_wan_sequence_read "$q/.seq")" = 0 ]
[ "$(gf_wan_sequence_next "$q")" = 1 ]
printf '7\n' > "$q/.seq"
: > "$q/ev-00000007"
[ "$(gf_wan_sequence_next "$q")" = 8 ]
: > "$q/ev-00000008"
if gf_wan_sequence_next "$q"; then echo 'sequence reuse accepted' >&2; exit 1; fi
state corrupt-queue
rm "$q/ev-00000008"
state events
: > "$q/ev-00000000"
state corrupt-queue
rm "$q/ev-00000000"
: > "$q/ev-bad"
state corrupt-queue
rm "$q/ev-bad"
printf '7\n\n' > "$q/.seq"
if gf_wan_sequence_read "$q/.seq"; then echo 'extra record accepted' >&2; exit 1; fi
printf '7' > "$q/.seq"
if gf_wan_sequence_read "$q/.seq"; then echo 'missing newline accepted' >&2; exit 1; fi
printf '99999999\n' > "$q/.seq"
if gf_wan_sequence_next "$q"; then echo 'generation overflow accepted' >&2; exit 1; fi
rm "$q/.seq"
if gf_wan_sequence_next "$q"; then echo 'lost generation accepted' >&2; exit 1; fi
echo 'OK: WAN runtime state classification with private kernel readers'
