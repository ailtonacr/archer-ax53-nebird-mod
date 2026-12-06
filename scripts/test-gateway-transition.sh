#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/transition.sh"
. "$LIB/layout.sh"
. "$LIB/rtl8367s.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
platform() {
    echo "$1" >> "$tmp/log"
    [ "$1" != "${FAIL_STEP:-}" ]
}
expect() {
    actual=$(cat "$tmp/log")
    [ "$actual" = "$1" ] || { echo "wrong transaction order" >&2; exit 1; }
}
takeover='primary-layout
local-services-off
snapshot-profile
fence-primary
verify-fenced
prepare-firewall
enable-local-wan
verify-fenced
claim-gateway
start-routing
start-dns-dhcp
verify-fenced
verify-local-gateway'
ret='verify-fenced
verify-local-gateway
primary-ready-isolated
stop-dns-dhcp
stop-routing
disable-local-wan
release-gateway
local-services-off
verify-fenced
open-primary-wan-test
verify-primary-wan
reconnect-primary
local-services-off
primary-layout
verify-primary-forwarding'
: > "$tmp/log"; gf_takeover; expect "$takeover"
: > "$tmp/log"; gf_return; expect "$ret"
# A failed phase must prevent subsequent phases, especially gateway claim
# and reconnection. Test every named failure in each direction.
for direction in takeover return; do
    case "$direction" in takeover) expected=$takeover;; return) expected=$ret;; esac
    for step in $expected; do
        : > "$tmp/log"
        FAIL_STEP=$step
        if "gf_$direction"; then echo "unexpected success: $step" >&2; exit 1; fi
        expected_prefix=$(printf '%s\n' "$expected" | awk -v step="$step" '{print} $0 == step {exit}')
        if [ "$step" = verify-primary-wan ]; then expected_prefix="$expected_prefix
close-primary-wan-test
verify-isolated-layout
local-services-off
restore-firewall
restore-local-wan
restore-gateway
restore-routing
restore-dns-dhcp
verify-fenced
verify-local-gateway"; fi
        # After a failed reconnect, post-reconnect layout/service check
        # or forwarding check, try to recover fencing. A persistent failure
        # in the same named step may still prevent restoration.
        if [ "$direction" = return ] || [ "$direction" = recover_primary ]; then
            case "$step" in
                reconnect-primary|primary-layout|verify-primary-forwarding)
                    expected_prefix="$expected_prefix
recover-return-fence
verify-isolated-layout
local-services-off
restore-firewall
restore-local-wan
restore-gateway
restore-routing
restore-dns-dhcp
verify-fenced
verify-local-gateway";;
            esac
        fi
        expect "$expected_prefix"
    done
done
unset FAIL_STEP
recovery='normalize-fence
close-wan-test-if-open
verify-fenced
recover-local-wan
recover-l3
local-services-off
verify-isolated-layout'
: > "$tmp/log"; gf_recover_isolated; expect "$recovery"
primary_recovery='local-services-off
verify-isolated-layout
primary-ready-isolated
open-primary-wan-test
verify-primary-wan
reconnect-primary
local-services-off
primary-layout
verify-primary-forwarding'
: > "$tmp/log"; gf_recover_primary; expect "$primary_recovery"
for direction in recover_isolated recover_primary; do
    case "$direction" in recover_isolated) expected=$recovery;; *) expected=$primary_recovery;; esac
    for step in $expected; do
        : > "$tmp/log"; FAIL_STEP=$step
        if "gf_$direction"; then exit 1; fi
        expected_prefix=$(printf '%s\n' "$expected" | awk -v step="$step" '{print} $0 == step {exit}')
        if [ "$step" = verify-primary-wan ]; then expected_prefix="$expected_prefix
close-primary-wan-test
verify-isolated-layout
local-services-off
restore-firewall
restore-local-wan
restore-gateway
restore-routing
restore-dns-dhcp
verify-fenced
verify-local-gateway"; fi
        # After a failed reconnect, post-reconnect layout/service check
        # or forwarding check, try to recover fencing. A persistent failure
        # in the same named step may still prevent restoration.
        if [ "$direction" = return ] || [ "$direction" = recover_primary ]; then
            case "$step" in
                reconnect-primary|primary-layout|verify-primary-forwarding)
                    expected_prefix="$expected_prefix
recover-return-fence
verify-isolated-layout
local-services-off
restore-firewall
restore-local-wan
restore-gateway
restore-routing
restore-dns-dhcp
verify-fenced
verify-local-gateway";;
            esac
        fi
        expect "$expected_prefix"
    done
done
unset FAIL_STEP
# Inject a one-shot failure AFTER reconnection and assert compensation.
platform() {
    echo "$1" >> "$tmp/log"
    if [ "$1" = local-services-off ] &&
        grep -qx reconnect-primary "$tmp/log" && [ ! -e "$tmp/injected" ]; then
        : > "$tmp/injected"
        return 1
    fi
    return 0
}
: > "$tmp/log"
rc=0; gf_return || rc=$?
[ "$rc" -eq 42 ]
grep -qx recover-return-fence "$tmp/log"
[ "$(tail -1 "$tmp/log")" = verify-local-gateway ]
rm -f "$tmp/injected"
# Unknown/failed fencing never reaches fallback restore.
platform() {
    echo "$1" >> "$tmp/log"
    case "$1" in reconnect-primary|recover-return-fence) return 1;; esac
}
: > "$tmp/log"; rc=0; gf_return || rc=$?
[ "$rc" -eq 1 ]
! grep -qx restore-firewall "$tmp/log"
platform() {
    echo "$1" >> "$tmp/log"
    [ "$1" != "${FAIL_STEP:-}" ]
}
# Failed WAN trial is a recoverable outcome only after every fallback step.
: > "$tmp/log"
FAIL_STEP=verify-primary-wan
rc=0; gf_return || rc=$?
[ "$rc" -eq 42 ]
platform() {
    echo "$1" >> "$tmp/log"
    [ "$1" != verify-primary-wan ] && [ "$1" != restore-routing ]
}
: > "$tmp/log"
rc=0; gf_return || rc=$?
[ "$rc" -eq 1 ]
! grep -qx restore-dns-dhcp "$tmp/log"
! grep -qx reconnect-primary "$tmp/log"
unset FAIL_STEP
# VID 99 is only a test fixture, never a production allocation.
[ "$(gf_layout primary 99)" = "$(printf '%s\n' '4094 3 1' '2 65566 28' '99 65538 0')" ]
[ "$(gf_layout fenced 99)" = "$(printf '%s\n' '4094 1 1' '2 65564 28' '99 65538 0')" ]
[ "$(gf_layout fallback 99)" = "$(printf '%s\n' '4094 65537 1' '2 65564 28' '99 65538 0')" ]
for vid in 0 1 2 4094 4095 invalid 099; do
    if gf_layout primary "$vid"; then echo "invalid control VID accepted" >&2; exit 1; fi
done
# Shipped adapter must fail closed: board qualification is not installed.
if GF_LIB_ROOT="$LIB" sh "$LIB/board-adapter" preflight; then
    echo "unqualified adapter accepted" >&2; exit 1
fi
# Exercise concrete in-place VLAN commands with no device access.
rtl_write() { printf '%s\n' "$*" >> "$tmp/log"; }
rtl_verify() { printf 'verify %s %s\n' "$@" >> "$tmp/log"; }
: > "$tmp/log"; rtl_fence 99
expect 'verify primary 99
vlan set 4094 1 1
verify wan-fenced 99
vlan set 2 65564 28
verify lan-fenced 99
port pvid set 1 99 0
verify fenced 99'
: > "$tmp/log"; rtl_enable_local_wan 99
expect 'verify fenced 99
vlan set 4094 65537 1
verify fallback 99'
: > "$tmp/log"; rtl_disable_local_wan 99
expect 'verify fallback 99
vlan set 4094 1 1
verify fenced 99'
: > "$tmp/log"; rtl_reconnect 99
expect 'verify wan-test 99
port pvid set 1 2 0
verify wan-test-pvid 99
vlan set 2 65566 28
verify primary 99'
: > "$tmp/log"; rtl_open_wan_test 99
expect 'verify fenced 99
vlan set 4094 3 1
verify wan-test 99'
: > "$tmp/log"; rtl_close_wan_test 99
expect 'verify wan-test 99
vlan set 4094 1 1
verify fenced 99'
: > "$tmp/log"; if rtl_fence 2; then exit 1; fi
[ ! -s "$tmp/log" ]
# Stateful mock: known intermediate layouts converge to fenced;
# unknown state makes no writes.
rtl_verify() { [ "$1" = "$mock_layout" ]; }
rtl_write() {
    printf '%s\n' "$*" >> "$tmp/log"
    case "$mock_layout:$*" in
        'wan-fenced:vlan set 2 65564 28'|'wan-test-pvid:vlan set 4094 1 1') mock_layout=lan-fenced;;
        'lan-fenced:port pvid set 1 99 0') mock_layout=fenced;;
        *) return 1;;
    esac
}
for initial in wan-fenced lan-fenced wan-test-pvid fenced; do
    mock_layout=$initial
    : > "$tmp/log"
    rtl_normalize_fence 99
    [ "$mock_layout" = fenced ]
done
mock_layout=unknown; : > "$tmp/log"
if rtl_normalize_fence 99; then exit 1; fi
[ ! -s "$tmp/log" ]
# Data-only L3 profile validation, using documentation-only test addresses.
. "$LIB/platform-l3.sh"
cat > "$tmp/profile" <<'EOF'
wan_ip=192.168.0.250
dhcp_start=172.24.0.210
dhcp_end=172.24.0.220
dns1=192.0.2.1
dns2=192.0.2.2
EOF
gf_l3_load "$tmp/profile"
[ "$GF_WAN_IP" = 192.168.0.250 ] && [ "$GF_POOL_START" = 172.24.0.210 ]
sed 's/192.168.0.250/192.168.0.3/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "primary WAN collision accepted" >&2; exit 1; fi
sed 's/172.24.0.210/172.24.0.52/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "reserved pool collision accepted" >&2; exit 1; fi
sed 's/172.24.0.210/172.24.0.113/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "observed VM address collision accepted" >&2; exit 1; fi
sed 's/192.0.2.1$/172.31.0.53/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "future LAN DNS dependency accepted" >&2; exit 1; fi
echo "wan_ip=192.168.0.249" >> "$tmp/profile"
if gf_l3_load "$tmp/profile"; then echo "duplicate profile accepted" >&2; exit 1; fi
# Policy routing probes are pure mock functions, never live ip commands.
gf_ip() {
    case "$*" in
        "-4 route show table 203") printf '%s' "${MOCK_TABLE:-}"; return "${MOCK_TABLE_RC:-0}";;
        "-4 rule show") printf '%s' "${MOCK_RULES:-}"; return "${MOCK_RULES_RC:-0}";;
        *) return 99;;
    esac
}
GF_WAN_IP=192.168.0.250
gf_routing_off
MOCK_RULES='10304: from 192.168.0.250 lookup 203'
if gf_routing_off; then exit 1; fi
gf_rule_matches "$MOCK_RULES" 10304 192.168.0.250/32
MOCK_RULES_RC=2
if gf_routing_off; then exit 1; fi
MOCK_RULES_RC=0; MOCK_RULES=
MOCK_TABLE_RC=2; MOCK_TABLE='permission denied'
if gf_routing_off; then exit 1; fi
MOCK_TABLE='Error: ipv4: FIB table does not exist.'
gf_routing_off
# Qualification refuses a managed profile different from the fixed topology.
. "$LIB/managed-profile.sh"
cat > "$tmp/managed" <<'EOF'
enabled="1"
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="4 2 3"
cpu_lan=1
cpu_wan=0
EOF
gf_managed_profile_matches "$tmp/managed"
sed 's/trunk_port=1/trunk_port=2/' "$tmp/managed" > "$tmp/bad"
if gf_managed_profile_matches "$tmp/bad"; then exit 1; fi
sed 's/access_ports="4 2 3"/access_ports="4 2 2"/' "$tmp/managed" > "$tmp/bad"
if gf_managed_profile_matches "$tmp/bad"; then exit 1; fi
sed 's/dns1=192.0.2.1/dns1=172.24.0.53/' "$tmp/profile" > "$tmp/bad"
# Remove the deliberately duplicated WAN field from the earlier negative test.
sed -i '$d' "$tmp/bad"
if gf_l3_load "$tmp/bad"; then exit 1; fi
# Verify chain absence does not turn a failed read into success.
gf_ipt() { printf '%s' "${MOCK_IPT:-}"; return "${MOCK_IPT_RC:-0}"; }
gf_chain_absent filter AX53GF_IN
MOCK_IPT_RC=1
if gf_chain_absent filter AX53GF_IN; then exit 1; fi
MOCK_IPT_RC=0; MOCK_IPT='-N AX53GF_IN'
if gf_chain_absent filter AX53GF_IN; then exit 1; fi
MOCK_IPT='-A INPUT -j AX53GF_IN'
if gf_chain_absent filter AX53GF_IN; then exit 1; fi
echo "OK: ordered transition contract, isolated recovery, masks, topology and L3 configuration"
