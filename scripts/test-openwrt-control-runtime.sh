#!/bin/sh
# OpenWrt native WAN discovery & control-link tests.
# Verifies OpenWrt discovers its own WAN interface, CIDR, and default gateway
# dynamically from native Linux routes/addresses WITHOUT platform.conf or any
# knowledge of AX53's contingency WAN profile.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/openwrt/gateway-failover/control-runtime.sh"

GF_CONTROL_IP=192.168.250.1 GF_PEER_IP=192.168.250.2 GF_CONTROL_VID=99 GF_CONTROL_IF=eth1.99
DEV=eth3 CONTROL_ROUTE=direct CONTROL_ADDR=good CONTROL_LINK=good V6=link
WAN_ADDR=good WAN_ROUTE=good PING=good FORWARD=1 FW=1 WAN_DEV=eth0
MODEM_FIB=good WAN_FIB=good FORWARD_FIB=good
WAN_IP=192.168.0.21 WAN_PRE=24 WAN_GW=192.168.0.1
DHCP_START=100 DHCP_LIMIT=150

uci() {
    case "$*" in
        '-q get network.ax53_control.device') echo "$DEV";;
        '-q get network.wan.device') echo "$WAN_DEV";;
        '-q get network.wan.proto') echo dhcp;;
        '-q get dhcp.lan.start') echo "$DHCP_START";;
        '-q get dhcp.lan.limit') echo "$DHCP_LIMIT";;
        *) return 1;;
    esac
}
ip() {
    case "$*" in
        "-d link show dev $DEV")
            if [ "$CONTROL_LINK" = master ]; then echo "$DEV: master br-lan"; return; fi
            if [ "$DEV" = ax53ctrl ] || [ "$CONTROL_LINK" = doubletag ]; then echo 'vlan protocol 802.1Q id 99'; else echo 'link/ether'; fi;;
        "-4 addr show dev $DEV")
            echo "inet $GF_PEER_IP/30 scope global $DEV"
            [ "$CONTROL_ADDR" = good ] || echo "inet 192.168.250.3/30 scope global $DEV";;
        "-6 addr show dev $DEV")
            if [ "$V6" = link ]; then echo 'inet6 fe80::1/64 scope link'; else echo 'inet6 fd00::1/64 scope global'; fi;;
        "-4 route get $GF_CONTROL_IP from $GF_PEER_IP")
            if [ "$CONTROL_ROUTE" = direct ]; then echo "$GF_CONTROL_IP dev $DEV"; else echo "$GF_CONTROL_IP via 172.24.0.1 dev br-lan"; fi;;
        '-4 addr show dev br-lan') echo 'inet 172.24.0.1/24 scope global br-lan';;
        "link show dev $WAN_DEV") echo "$WAN_DEV: UP";;
        "-4 addr show dev $WAN_DEV")
            case "$WAN_ADDR" in
                good) echo "inet $WAN_IP/$WAN_PRE scope global $WAN_DEV";;
                loopback) echo "inet 127.0.0.2/8 scope host $WAN_DEV";;
                lan_overlap) echo "inet 172.24.0.50/24 scope global $WAN_DEV";;
                ctrl_overlap) echo "inet 192.168.250.1/30 scope global $WAN_DEV";;
                broadcast) echo "inet 192.168.0.255/24 scope global $WAN_DEV";;
                duplicate) printf 'inet %s/%s scope global %s\ninet 192.168.0.22/24 scope global %s\n' "$WAN_IP" "$WAN_PRE" "$WAN_DEV" "$WAN_DEV";;
                empty) :;;
                error) return 2;;
            esac;;
        '-4 route show default')
            case "$WAN_ROUTE" in
                good) echo "default via $WAN_GW dev $WAN_DEV";;
                wrong_subnet) echo "default via 198.51.100.1 dev $WAN_DEV";;
                same_as_ip) echo "default via $WAN_IP dev $WAN_DEV";;
                empty) :;;
            esac;;
        "-4 route get $WAN_GW from $WAN_IP")
            case "$MODEM_FIB" in good) echo "$WAN_GW dev $WAN_DEV";; via) echo "$WAN_GW via 192.168.0.2 dev $WAN_DEV";; error) return 2;; esac;;
        "-4 route get 1.1.1.1 from $WAN_IP"|"-4 route get 8.8.8.8 from $WAN_IP")
            case "$WAN_FIB" in good) echo "$4 via $WAN_GW dev $WAN_DEV";; wrong) echo "$4 via 172.24.0.1 dev br-lan";; duplicate) echo "$4 via $WAN_GW dev $WAN_DEV dev $WAN_DEV";; error) return 2;; esac;;
        '-4 route get 1.1.1.1 from 172.24.0.2 iif br-lan'|'-4 route get 8.8.8.8 from 172.24.0.2 iif br-lan')
            case "$FORWARD_FIB" in good) echo "$4 from 172.24.0.2 via $WAN_GW dev $WAN_DEV iif br-lan";; wrong) echo "$4 via 192.168.99.9 dev $WAN_DEV";; error) return 2;; esac;;
        *) return 99;;
    esac
}
(
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    GF_OWRT_UDP_TABLE="$tmp/udp"
    GF_OWRT_TCP_TABLE="$tmp/tcp"
    pidof() { [ "$1" = dnsmasq ]; }
    printf 'header\n 0: 010018AC:0035 00000000:0000 07\n 1: 00000000:0043 00000000:0000 07\n' > "$GF_OWRT_UDP_TABLE"
    printf 'header\n 0: 010018AC:0035 00000000:0000 0A\n' > "$GF_OWRT_TCP_TABLE"
    gf_owrt_lan_services_ready
    : > "$GF_OWRT_TCP_TABLE"
    if gf_owrt_lan_services_ready; then exit 1; fi
    printf 'header\n 0: 010018AC:0035 00000000:0000 0A\n' > "$GF_OWRT_TCP_TABLE"
    printf 'header\n 0: 010018AC:0035 00000000:0000 07\n' > "$GF_OWRT_UDP_TABLE"
    if gf_owrt_lan_services_ready; then exit 1; fi
)
gf_owrt_forwarding() { echo "$FORWARD"; }
gf_owrt_firewall_present() { [ "$FW" = 1 ]; }
SERVICES=1
gf_owrt_lan_services_ready() { [ "$SERVICES" = 1 ]; }
ping() { [ "$1" = -I ] && [ "$2" = "$WAN_IP" ] || return 2; case "$PING" in good) return 0;; down) return 1;; error) return 2;; esac; }

gf_owrt_control_ready
DEV=ax53ctrl; gf_owrt_control_ready
DEV=br-lan; if gf_owrt_control_ready; then exit 1; fi
DEV=eth3
CONTROL_ROUTE=via; if gf_owrt_control_ready; then exit 1; fi; CONTROL_ROUTE=direct
CONTROL_ADDR=bad; if gf_owrt_control_ready; then exit 1; fi; CONTROL_ADDR=good
CONTROL_LINK=master; if gf_owrt_control_ready; then exit 1; fi
CONTROL_LINK=doubletag; if gf_owrt_control_ready; then exit 1; fi; CONTROL_LINK=good
V6=global; if gf_owrt_control_ready; then exit 1; fi; V6=link

[ "$(gf_owrt_primary_state)" = healthy ]
[ "$(gf_owrt_operational_info)" = "wan=192.168.0.21/24,gw=192.168.0.1,pool=172.24.0.100-172.24.0.249" ]

# Native discovery across completely different WAN subnets, CGNAT, public IPs, and prefixes (/16, /22, /24, /30)
for tuple in \
    "192.168.0.250 24 192.168.0.1" \
    "192.168.15.42 24 192.168.15.1" \
    "10.10.5.21 23 10.10.4.1" \
    "100.64.8.19 22 100.64.8.1" \
    "203.0.113.2 30 203.0.113.1"; do
    set -- $tuple
    WAN_IP=$1 WAN_PRE=$2 WAN_GW=$3
    [ "$(gf_owrt_primary_state)" = healthy ]
done

WAN_IP=192.168.0.21 WAN_PRE=24 WAN_GW=192.168.0.1
WAN_ADDR=empty; [ "$(gf_owrt_primary_state)" = ready ]
for WAN_ADDR in loopback lan_overlap ctrl_overlap broadcast duplicate error; do
    [ "$(gf_owrt_primary_state)" = not-ready ]
done
WAN_ADDR=good
WAN_ROUTE=empty; [ "$(gf_owrt_primary_state)" = ready ]
for WAN_ROUTE in wrong_subnet same_as_ip; do
    [ "$(gf_owrt_primary_state)" = not-ready ]
done
WAN_ROUTE=good
PING=down; [ "$(gf_owrt_primary_state)" = upstream-down ]
PING=error; [ "$(gf_owrt_primary_state)" = not-ready ]; PING=good
FORWARD=0; [ "$(gf_owrt_primary_state)" = degraded ]; [ "$(gf_owrt_primary_state_legacy)" = not-ready ]; FORWARD=1
FW=0; [ "$(gf_owrt_primary_state)" = degraded ]; FW=1
SERVICES=0; [ "$(gf_owrt_primary_state)" = degraded ]; SERVICES=1
WAN_DEV=br-lan; [ "$(gf_owrt_primary_state)" = not-ready ]; WAN_DEV=eth0

# GF3 rollback remains dynamic when no primary pool is configured in its
# optional platform profile; Build17 loads an explicit local health profile.
DHCP_START=50
[ "$(gf_owrt_lan_pool)" = "172.24.0.50-172.24.0.199" ]
DHCP_START=100
profile=$(mktemp)
trap 'rm -f "$profile"' EXIT INT TERM
cat > "$profile" <<'PROFILE'
primary_pool_start=172.24.0.100
primary_pool_end=172.24.0.249
fallback_pool_start=172.24.0.60
fallback_pool_end=172.24.0.89
PROFILE
gf_owrt_health_profile_load "$profile"
gf_owrt_pool_compatible
DHCP_START=60; [ "$(gf_owrt_primary_state)" = not-ready ]; DHCP_START=100
sed 's/primary_pool_start=172.24.0.100/primary_pool_start=172.24.0.120/' "$profile" > "$profile.changed"
if gf_owrt_health_profile_load "$profile.changed"; then exit 1; fi
rm -f "$profile.changed"
sed 's/fallback_pool_start=172.24.0.60/fallback_pool_start=172.24.0.200/' "$profile" > "$profile.bad"
if gf_owrt_health_profile_load "$profile.bad"; then exit 1; fi
rm -f "$profile.bad"

# BusyBox ip without -d fallback
(
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    export GF_OWRT_VLAN_CONFIG="$tmp/vlan.config" GF_OWRT_VLAN_DIR="$tmp/vlan" GF_OWRT_SYS_NET="$tmp/sys"
    mkdir -p "$GF_OWRT_VLAN_DIR" "$GF_OWRT_SYS_NET/eth3" "$GF_OWRT_SYS_NET/ax53ctrl"
    cat > "$GF_OWRT_VLAN_CONFIG" <<'VCFG'
VLAN Dev name	 | VLAN ID
Name-Type: VLAN_NAME_TYPE_RAW_PLUS_VID_NO_PAD
eth1.2         | 2  | eth1
VCFG
    ip() {
        case "$*" in
            "-d link show dev "*) return 1;;
            "link show dev $DEV") echo "$DEV: <BROADCAST,MULTICAST,UP>";;
            "-4 addr show dev $DEV") echo "inet $GF_PEER_IP/30 scope global $DEV";;
            "-6 addr show dev $DEV") echo 'inet6 fe80::1/64 scope link';;
            "-4 route get $GF_CONTROL_IP from $GF_PEER_IP") echo "$GF_CONTROL_IP dev $DEV";;
            *) return 99;;
        esac
    }
    DEV=eth3
    gf_owrt_control_ready
    : > "$GF_OWRT_SYS_NET/eth3/master"
    if gf_owrt_control_ready; then exit 1; fi
    rm "$GF_OWRT_SYS_NET/eth3/master"
    DEV=ax53ctrl
    if gf_owrt_control_ready; then exit 1; fi
    printf 'ax53ctrl | 99 | eth1\n' >> "$GF_OWRT_VLAN_CONFIG"
    gf_owrt_control_ready
)
echo 'OK: OpenWrt native dynamic WAN discovery across arbitrary subnets/prefixes and isolated control readiness'
