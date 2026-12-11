#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/platform-l3.sh"
GF_UPSTREAM=192.168.0.1 GF_WAN_PREFIX=24 GF_WAN_NET=192.168.0.0/24
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM HUP
GF_RUN="$tmp/dns"; GF_WAN_IP=192.168.0.250
mkdir "$GF_RUN"
fail() { echo "FAIL: $*" >&2; exit 1; }
# State files model only the exact resources expected from this platform.
# Unexpected command strings fail the test instead of touching the host.
remove_line() {
    awk -v line="$2" '$0!=line' "$1" > "$1.new" && mv "$1.new" "$1"
}
gf_forwarding_get() { cat "$tmp/forwarding"; }
gf_forwarding_set() {
    case "$1" in 0|1) printf '%s\n' "$1" > "$tmp/forwarding";; *) return 99;; esac
}
gf_l3_stop_dns() {
    rm -f "$GF_RUN/dnsmasq.pid" "$GF_RUN/dnsmasq.identity"
}
gf_ip() {
    printf '%s\n' "$*" >> "$tmp/ip.calls"
    case "$*" in
        '-4 rule show') cat "$tmp/rules";;
        '-4 route show table 203') cat "$tmp/routes";;
        '-4 addr show dev br-lan') cat "$tmp/lan";;
        '-4 addr show dev eth1.4094') cat "$tmp/wan";;
        '-4 rule del priority 10303 from 172.24.0.0/24 lookup 203')
            remove_line "$tmp/rules" '10303: from 172.24.0.0/24 lookup 203';;
        '-4 rule del priority 10304 from 192.168.0.250/32 lookup 203')
            remove_line "$tmp/rules" '10304: from 192.168.0.250 lookup 203';;
        '-4 route del default via 192.168.0.1 dev eth1.4094 table 203')
            remove_line "$tmp/routes" 'default via 192.168.0.1 dev eth1.4094';;
        '-4 route del 192.168.0.0/24 dev eth1.4094 scope link table 203')
            remove_line "$tmp/routes" '192.168.0.0/24 dev eth1.4094 scope link';;
        '-4 route del 172.24.0.0/24 dev br-lan scope link table 203')
            remove_line "$tmp/routes" '172.24.0.0/24 dev br-lan scope link';;
        'addr del 172.24.0.1/24 dev br-lan')
            remove_line "$tmp/lan" 'inet 172.24.0.1/24 scope global br-lan';;
        'addr del 192.168.0.250/24 dev eth1.4094')
            remove_line "$tmp/wan" 'inet 192.168.0.250/24 scope global eth1.4094';;
        *) echo "unexpected ip command: $*" >&2; return 99;;
    esac
}
gf_ipt() {
    printf '%s\n' "$*" >> "$tmp/ipt.calls"
    table=filter
    if [ "$1" = -t ]; then table=$2; shift 2; fi
    case "$table" in filter|nat) ;; *) return 99;; esac
    file="$tmp/$table"
    case "$1:$#" in
        -S:1) cat "$file";;
        -S:2) awk -v c="$2" '$2==c {print}' "$file";;
        -D:4)
            [ "$3" = -j ] || return 99
            remove_line "$file" "-A $2 -j $4";;
        -F:2)
            case "$2" in AX53GF_IN|AX53GF_FWD|AX53GF_NAT) ;; *) return 99;; esac
            awk -v c="$2" '!($1=="-A" && $2==c)' "$file" > "$file.new" && mv "$file.new" "$file";;
        -X:2)
            case "$2" in AX53GF_IN|AX53GF_FWD|AX53GF_NAT) ;; *) return 99;; esac
            remove_line "$file" "-N $2";;
        *) echo "unexpected iptables command: $*" >&2; return 99;;
    esac
}
# A power loss halfway through release: one policy rule, one route, one
# address, an unhooked chain, a hooked chain and stale service records.
printf '1\n' > "$tmp/forwarding"
printf '%s\n' '10304: from 192.168.0.250 lookup 203' '32766: from all lookup main' > "$tmp/rules"
printf '%s\n' 'default via 192.168.0.1 dev eth1.4094' > "$tmp/routes"
printf '%s\n' 'inet 172.24.0.2/24 scope global br-lan' > "$tmp/lan"
printf '%s\n' 'inet 192.168.0.250/24 scope global eth1.4094' > "$tmp/wan"
cat > "$tmp/filter" <<'EOF'
-P INPUT ACCEPT
-P FORWARD DROP
-N AX53GF_IN
-N AX53GF_FWD
-A INPUT -i lo -j ACCEPT
-A FORWARD -j AX53GF_FWD
-A AX53GF_IN -i eth1.4094 -j DROP
-A AX53GF_FWD -j DROP
EOF
printf '%s\n' '-P POSTROUTING ACCEPT' '-A POSTROUTING -s 10.0.0.0/8 -j MASQUERADE' > "$tmp/nat"
: > "$GF_RUN/dnsmasq.pid"; : > "$GF_RUN/dnsmasq.identity"
gf_l3_recover || fail "partial recovery"
gf_l3_off || fail "local L3 not off"
[ "$(cat "$tmp/forwarding")" = 0 ] || fail forwarding
grep -Fxq '32766: from all lookup main' "$tmp/rules" || fail "main rule removed"
grep -Fxq 'inet 172.24.0.2/24 scope global br-lan' "$tmp/lan" || fail "management IP removed"
grep -Fxq -- '-A INPUT -i lo -j ACCEPT' "$tmp/filter" || fail "unrelated firewall removed"
grep -Fxq -- '-A POSTROUTING -s 10.0.0.0/8 -j MASQUERADE' "$tmp/nat" || fail "unrelated NAT removed"
! grep -Fq 'route flush' "$tmp/ip.calls" || fail "route table flushed"
gf_l3_recover || fail "recovery not repeatable"
# A conflicting priority must never be deleted.
printf '%s\n' '10303: from 10.0.0.0/8 lookup 99' >> "$tmp/rules"
: > "$tmp/ip.calls"
if gf_rule_remove 10303 172.24.0.0/24; then fail "foreign rule accepted"; fi
! grep -Fq 'rule del' "$tmp/ip.calls" || fail "foreign rule deleted"
# A foreign chain reference must also block cleanup.
printf '%s\n' '-N AX53GF_IN' '-A FORWARD -j AX53GF_IN' >> "$tmp/filter"
: > "$tmp/ipt.calls"
if gf_remove_chain filter INPUT AX53GF_IN; then fail "foreign jump accepted"; fi
! grep -Eq '(^| )-(D|F|X)( |$)' "$tmp/ipt.calls" || fail "foreign firewall changed"
echo "OK: partial IPv4 recovery, repeated cleanup and resource ownership guards (mock)"

# Stable-state verification must not confuse owned partial resources with a
# functioning firewall. No network commands are invoked by this fixture.
cat > "$tmp/filter" <<'FILTER'
-P INPUT ACCEPT
-P FORWARD DROP
-N AX53GF_IN
-N AX53GF_FWD
-A INPUT -j AX53GF_IN
-A FORWARD -j AX53GF_FWD
-A AX53GF_IN -i eth1.4094 -m state --state RELATED,ESTABLISHED -j ACCEPT
-A AX53GF_IN -i eth1.4094 -j DROP
-A AX53GF_IN -d 172.24.0.1/32 -i br-lan -p udp -m udp --dport 53 -j ACCEPT
-A AX53GF_IN -d 172.24.0.1/32 -i br-lan -p tcp -m tcp --dport 53 -j ACCEPT
-A AX53GF_IN -i br-lan -p udp -m udp --dport 67 -j ACCEPT
-A AX53GF_IN -j RETURN
-A AX53GF_FWD -s 172.24.0.0/24 -i br-lan -o eth1.4094 -j ACCEPT
-A AX53GF_FWD -d 172.24.0.0/24 -i eth1.4094 -o br-lan -m state --state RELATED,ESTABLISHED -j ACCEPT
-A AX53GF_FWD -j DROP
FILTER
cat > "$tmp/nat" <<'NAT'
-P POSTROUTING ACCEPT
-N AX53GF_NAT
-A POSTROUTING -j AX53GF_NAT
-A AX53GF_NAT -s 172.24.0.0/24 -o eth1.4094 -j MASQUERADE
NAT
gf_firewall_verify || fail "complete firewall rejected"
cp "$tmp/filter" "$tmp/filter.good"; cp "$tmp/nat" "$tmp/nat.good"
sed '/^-A AX53GF_/d' "$tmp/filter.good" > "$tmp/filter"
sed '/^-A AX53GF_/d' "$tmp/nat.good" > "$tmp/nat"
if gf_firewall_verify; then fail "empty chains accepted"; fi
cp "$tmp/filter.good" "$tmp/filter"; cp "$tmp/nat.good" "$tmp/nat"
gf_firewall_partial_owned || fail "complete rules not owned"
sed '/^-A AX53GF_IN /d' "$tmp/filter.good" > "$tmp/filter"
gf_firewall_partial_owned || fail "partial owned rules rejected"
printf '%s\n' '-A OUTPUT -j AX53GF_IN' >> "$tmp/filter"
if gf_firewall_partial_owned; then fail "foreign reference accepted"; fi
cp "$tmp/filter.good" "$tmp/filter"
printf '%s\n' '-N AX53GF_UNKNOWN' >> "$tmp/filter"
if gf_firewall_partial_owned; then fail "unknown chain accepted"; fi
cp "$tmp/filter.good" "$tmp/filter"
printf '%s\n' '-A AX53GF_IN -i eth1.4094 -m state --state ESTABLISHED,RELATED -j ACCEPT' >> "$tmp/filter"
if gf_firewall_partial_owned; then fail "duplicate equivalent rule accepted"; fi
cp "$tmp/filter.good" "$tmp/filter"
printf '%s\n' '-N AX53GF_IN' >> "$tmp/nat"
if gf_firewall_partial_owned; then fail "wrong table chain accepted"; fi
cp "$tmp/nat.good" "$tmp/nat"
sed '/MASQUERADE/d' "$tmp/nat.good" > "$tmp/nat"
if gf_firewall_verify; then fail "missing NAT accepted"; fi
cp "$tmp/nat.good" "$tmp/nat"
printf '%s\n' '0: from all lookup local' '10303: from 172.24.0.0/24 lookup 203' '10304: from 192.168.0.250 lookup 203' > "$tmp/rules"
printf '%s\n' 'default via 192.168.0.1 dev eth1.4094' > "$tmp/routes"
if gf_routing_verify; then fail "missing connected routes accepted"; fi
printf '%s\n' '192.168.0.0/24 dev eth1.4094 scope link' '172.24.0.0/24 dev br-lan scope link' >> "$tmp/routes"
gf_routing_verify || fail "complete routes rejected"
cp "$tmp/rules" "$tmp/rules.good"
printf '%s\n' '100: from 172.24.0.0/24 lookup main' >> "$tmp/rules"
if gf_routing_verify; then fail "shadowing RPDB rule accepted"; fi
cp "$tmp/rules.good" "$tmp/rules"
printf '%s\n' '20000: from all lookup 203' >> "$tmp/rules"
if gf_routing_verify; then fail "foreign fallback table rule accepted"; fi
cp "$tmp/rules.good" "$tmp/rules"
echo "OK: exact stable firewall and routing verification (mock)"
# Validate the combined filter layout, not just each chain independently.
. "$LIB/control-contract.sh"
GF_CONTROL_IF=eth1.99 GF_PEER_IP=192.168.250.2
cat > "$tmp/control-prefix" <<'CTRL'
-N AX53CTRL_IN
-N AX53CTRL_FWD
-A INPUT -i eth1.99 -j AX53CTRL_IN
-A FORWARD -i eth1.99 -j AX53CTRL_FWD
-A FORWARD -o eth1.99 -j AX53CTRL_FWD
-A AX53CTRL_IN -s 192.168.250.2/32 -m state --state RELATED,ESTABLISHED -j ACCEPT
-A AX53CTRL_IN -j DROP
-A AX53CTRL_FWD -j DROP
CTRL
cat "$tmp/control-prefix" "$tmp/filter.good" > "$tmp/filter"
gf_firewall_verify || fail "combined control/fallback chains rejected"
{ printf '%s\n' '-A INPUT -j ACCEPT'; cat "$tmp/control-prefix" "$tmp/filter.good"; } > "$tmp/filter"
if gf_firewall_verify; then fail "combined firewall bypass accepted"; fi
unset GF_CONTROL_IF GF_PEER_IP
cp "$tmp/filter.good" "$tmp/filter"


# Existing lease DNS is optional; missing compatibility rules must fail.
GF_LEGACY_DNS=172.24.0.53
if gf_firewall_verify; then fail "legacy DNS rules missing"; fi
awk '/^-A AX53GF_IN -i br-lan -p udp -m udp --dport 67 / {
    print "-A AX53GF_IN -d 172.24.0.53/32 -i br-lan -p udp -m udp --dport 53 -j ACCEPT"
    print "-A AX53GF_IN -d 172.24.0.53/32 -i br-lan -p tcp -m tcp --dport 53 -j ACCEPT"
} {print}' "$tmp/filter.good" > "$tmp/filter"
gf_firewall_verify || fail "legacy DNS rules rejected"
printf '%s\n' 'inet 172.24.0.53/32 scope global br-lan' >> "$tmp/lan"
gf_legacy_verify || fail "DNS alias missing"
if gf_legacy_off; then fail "active legacy alias accepted as off"; fi
echo "OK: optional DNS compatibility and exact firewall verification (mock)"

GF_POOL_START=172.24.0.210
gf_ip() {
    case "$*" in
        '-4 route get 1.1.1.1 from 172.24.0.1'|'-4 route get 1.1.1.1 from 192.168.0.250')
            echo "1.1.1.1 via 192.168.0.1 dev eth1.4094";;
        '-4 route get 1.1.1.1 from 172.24.0.210 iif br-lan')
            echo "1.1.1.1 via 192.168.0.1 dev ${MOCK_OUT:-eth1.4094}";;
        *) return 99;;
    esac
}
gf_routing_paths_verify || fail "valid route lookups rejected"
MOCK_OUT=br-lan
if gf_routing_paths_verify; then fail "wrong actual forwarding path accepted"; fi
echo "OK: actual routing lookup contract (mock)"
