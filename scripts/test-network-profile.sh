#!/bin/bash
# Host-only data/profile tests; no network or service operations.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
. "$LIB/platform-l3.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$LIB"
GF_CONTROL_IP=192.168.250.1
valid() {
    cat <<PROFILE
wan_ip=10.10.5.250
wan_prefix=23
upstream_gateway=10.10.4.1
primary_wan_observed=10.10.5.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
PROFILE
}
valid > "$tmp/valid"
gf_l3_load "$tmp/valid"
[ "$GF_WAN_NET" = 10.10.4.0/23 ] && [ "$GF_WAN_PREFIX" = 23 ]
gf_l3_profile_print > "$tmp/canonical"
cmp "$tmp/valid" "$tmp/canonical"
digest=$(gf_network_context)
[ "${#digest}" -eq 64 ]
{ echo '# comment'; tac "$tmp/valid"; } > "$tmp/reordered"
gf_l3_load "$tmp/reordered"
[ "$(gf_network_context)" = "$digest" ]
sed 's/^dns2=.*/dns2=9.9.9.9/' "$tmp/valid" > "$tmp/changed"
gf_l3_load "$tmp/changed"
[ "$(gf_network_context)" != "$digest" ]
gf_l3_load "$tmp/valid"
gf_upstream_address_valid 10.10.5.21
gf_upstream_address_valid 10.10.4.2
for ip in 10.10.4.0 10.10.5.255 10.10.5.250 10.10.4.1 10.10.6.1 10.10.05.2; do
    if gf_upstream_address_valid "$ip"; then echo "accepted invalid WAN $ip"; exit 1; fi
done
for change in 'wan_ip=10.10.4.0' 'wan_ip=10.10.5.255' 'wan_prefix=31' 'wan_prefix=023' 'upstream_gateway=10.10.6.1' 'upstream_gateway=10.10.5.250' 'primary_wan_observed=10.10.5.250' 'primary_wan_observed=10.10.4.1' 'dhcp_start=172.24.0.53' 'dhcp_end=172.24.0.100' 'primary_dhcp_start=172.24.0.89' 'primary_dhcp_end=172.24.0.99' 'dns1=192.168.250.2' 'dns1=172.24.0.53'; do
    sed "s/^${change%%=*}=.*/$change/" "$tmp/valid" > "$tmp/bad"
    if gf_l3_load "$tmp/bad"; then echo "accepted invalid profile $change"; exit 1; fi
done
# Reject overlapping LAN, recovery and control networks.
for network in 172.24.0 192.168.10 192.168.250; do
    sed -e "s/^wan_ip=.*/wan_ip=$network.250/" -e 's/^wan_prefix=.*/wan_prefix=24/' -e "s/^upstream_gateway=.*/upstream_gateway=$network.1/" -e "s/^primary_wan_observed=.*/primary_wan_observed=$network.21/" "$tmp/valid" > "$tmp/bad"
    if gf_l3_load "$tmp/bad"; then echo "accepted overlap $network"; exit 1; fi
done
# Real routing verification consumes configured /23, not a hidden /24.
gf_l3_load "$tmp/valid"
gf_rules_read() { printf '%s\n' '0: from all lookup local' '10303: from 172.24.0.0/24 lookup 203' '10304: from 10.10.5.250 lookup 203'; }
gf_table_read() { printf '%s\n' 'default via 10.10.4.1 dev eth1.4094' "10.10.4.0/${MOCK_PREFIX:-23} dev eth1.4094 scope link" '172.24.0.0/24 dev br-lan scope link'; }
gf_routing_verify
MOCK_PREFIX=24
if gf_routing_verify; then exit 1; fi
# The CLI only edits private temp configuration, not network state.
sh "$CLI" init
[ "$(sh "$CLI" network-profile)" = "$(printf "configured=no\nrevision=none")" ]
set -- 10.10.5.250 23 10.10.4.1 10.10.5.21 172.24.0.100 172.24.0.249 172.24.0.60 172.24.0.89 1.1.1.1 8.8.8.8 none
d="$GF_DATA_ROOT/gateway-failover"
touch "$d/commissioned.digest" "$d/lab-return.digest" "$GF_RUN_ROOT/gateway-failover.state"
sh "$CLI" set-network-profile none "$@" > "$tmp/saved"
revision=$(sed -n "s/^revision=//p" "$tmp/saved")
[ "${#revision}" -eq 64 ]
# Editing network profile clears volatile runtime state without invalidating
# commissioning receipts (so DNS/WAN/DHCP profile updates do not force re-commissioning).
[ -e "$d/commissioned.digest" ] && [ -e "$d/lab-return.digest" ] && [ ! -e "$GF_RUN_ROOT/gateway-failover.state" ]
cmp "$d/platform.conf" "$tmp/valid"
[ "$(stat -c %a "$d/platform.conf")" = 600 ]
sh "$CLI" network-profile > "$tmp/readback"
cmp "$tmp/saved" "$tmp/readback"
# A stale editor cannot overwrite a newly committed profile or invalidate receipts.
touch "$d/commissioned.digest"
if sh "$CLI" set-network-profile none "$@"; then exit 1; fi
test -e "$d/commissioned.digest"
cmp "$d/platform.conf" "$tmp/valid"
sh "$CLI" set-network-profile "$revision" "${@:1:9}" 9.9.9.9 none > "$tmp/changed-save"
new_revision=$(sed -n "s/^revision=//p" "$tmp/changed-save")
[ "$new_revision" != "$revision" ]
if sh "$CLI" set-network-profile "$revision" "$@"; then exit 1; fi
sh "$CLI" set-network-profile "$new_revision" "$@" > "$tmp/restored"
[ "$(sed -n "s/^revision=//p" "$tmp/restored")" = "$revision" ]

if sh "$CLI" set-network-profile "$revision" 10.10.4.1 "${@:2}"; then exit 1; fi
cmp "$d/platform.conf" "$tmp/valid"
printf 'pending:takeover\n' > "$d/journal"
if sh "$CLI" set-network-profile "$revision" "$@"; then exit 1; fi
printf 'stable:NORMAL\n' > "$d/journal"
sed -i 's/mode=disabled/mode=observe/' "$d/config"
if sh "$CLI" set-network-profile "$revision" "$@"; then exit 1; fi
sed -i 's/mode=observe/mode=disabled/' "$d/config"
touch "$d/control.pending"
if sh "$CLI" set-network-profile "$revision" "$@"; then exit 1; fi
rm "$d/control.pending"
cmp "$d/platform.conf" "$tmp/valid"
echo 'OK: configurable upstream/pool/DNS, profile digest, /23 routing, overlap rejection and safe persistence'
