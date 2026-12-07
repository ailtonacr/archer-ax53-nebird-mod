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
verify-return-source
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
# Inject at each ordinal operation, including repeated verification names.
# A successful compensation returns 42, not success; earlier failures
# retain pending intent and never advance to the WAN trial.
recovery='normalize-fence
close-wan-test-if-open
verify-fenced
recover-local-wan
recover-l3
local-services-off
verify-isolated-layout'
primary_recovery='local-services-off
verify-isolated-layout
primary-ready-isolated
open-primary-wan-test
verify-primary-wan
reconnect-primary
local-services-off
primary-layout
verify-primary-forwarding'
compensation='recover-return-fence
verify-isolated-layout
local-services-off
restore-firewall
restore-local-wan
restore-gateway
restore-routing
restore-dns-dhcp
verify-fenced
verify-local-gateway'
: > "$tmp/log"; gf_recover_isolated; expect "$recovery"
: > "$tmp/log"; gf_recover_primary; expect "$primary_recovery"
platform() {
    echo "$1" >> "$tmp/log"
    position=$((position+1))
    [ "$position" -ne "$fail_at" ] && [ "$position" -ne "${second_failure:-0}" ]
}
cases=0
for direction in takeover return recover_isolated recover_primary; do
    case "$direction" in
        takeover) expected=$takeover; trial=999;;
        return) expected=$ret; trial=10;;
        recover_isolated) expected=$recovery; trial=999;;
        recover_primary) expected=$primary_recovery; trial=4;;
    esac
    total=$(printf '%s\n' "$expected" | wc -l)
    fail_at=1
    while [ "$fail_at" -le "$total" ]; do
        : > "$tmp/log"; position=0; rc=0
        "gf_$direction" || rc=$?
        prefix=$(printf '%s\n' "$expected" | head -n "$fail_at")
        if [ "$fail_at" -ge "$trial" ]; then
            [ "$rc" -eq 42 ] || exit 1
            expect "$prefix
$compensation"
            # A second failure at every compensation step must halt there;
            # it must never be reported as a verified fallback.
            n=1
            comp_total=$(printf '%s\n' "$compensation" | wc -l)
            while [ "$n" -le "$comp_total" ]; do
                : > "$tmp/log"; position=0; rc=0
                second_failure=$((fail_at+n))
                "gf_$direction" || rc=$?
                [ "$rc" -eq 1 ] || exit 1
                expect "$prefix
$(printf '%s\n' "$compensation" | head -n "$n")"
                n=$((n+1)); cases=$((cases+1))
            done
            unset second_failure
        else
            [ "$rc" -eq 1 ] || exit 1
            expect "$prefix"
        fi
        fail_at=$((fail_at+1)); cases=$((cases+1))
    done
done
echo "OK: $cases ordinal transition/compensation failure injections"
# VID 99 is only a test fixture, never a production allocation.
[ "$(gf_layout primary 99)" = "$(printf '%s\n' '4094 3 1' '2 65566 28' '99 65538 0')" ]
[ "$(gf_layout fenced 99)" = "$(printf '%s\n' '4094 1 1' '2 65564 28' '99 65538 0')" ]
[ "$(gf_layout fallback 99)" = "$(printf '%s\n' '4094 65537 1' '2 65564 28' '99 65538 0')" ]
for vid in 0 1 2 3 4 5 4094 4095 invalid 099; do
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
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=192.0.2.1
dns2=192.0.2.2
EOF
gf_l3_load "$tmp/profile"
[ "$GF_WAN_IP" = 192.168.0.250 ] && [ "$GF_POOL_START" = 172.24.0.60 ]
sed 's/^wan_ip=.*/wan_ip=192.168.0.1/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "primary WAN collision accepted" >&2; exit 1; fi
sed 's/172.24.0.60/172.24.0.52/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "reserved pool collision accepted" >&2; exit 1; fi
sed 's/192.168.0.250/192.168.0.21/' "$tmp/profile" > "$tmp/bad"
if gf_l3_load "$tmp/bad"; then echo "observed primary WAN collision accepted" >&2; exit 1; fi
for range in '99 100' '100 149' '180 189' '249 250' '90 250'; do
    set -- $range
    sed -e "s/^dhcp_start=.*/dhcp_start=172.24.0.$1/" -e "s/^dhcp_end=.*/dhcp_end=172.24.0.$2/" "$tmp/profile" > "$tmp/bad"
    if gf_l3_load "$tmp/bad"; then echo "primary DHCP overlap accepted: $range" >&2; exit 1; fi
done
sed -e 's/^dhcp_start=.*/dhcp_start=172.24.0.113/' -e 's/^dhcp_end=.*/dhcp_end=172.24.0.119/' "$tmp/profile" > "$tmp/bad"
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
