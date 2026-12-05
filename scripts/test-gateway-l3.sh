#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/platform-l3.sh"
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
