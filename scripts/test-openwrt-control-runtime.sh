#!/bin/sh
# No real UCI, interface, firewall or packet mutation. All state is simulated.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/openwrt/gateway-failover/control-runtime.sh"
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh"
GF_UPSTREAM=192.168.0.1 GF_WAN_PREFIX=24 GF_WAN_NET=192.168.0.0/24
GF_WAN_IP=192.168.0.250
GF_CONTROL_IP=192.168.250.1 GF_PEER_IP=192.168.250.2 GF_CONTROL_VID=99
DEV=eth3 CONTROL_ROUTE=direct CONTROL_ADDR=good CONTROL_LINK=good V6=link
WAN_ADDR=good WAN_ROUTE=good PING=good FORWARD=1 FW=1 WAN_DEV=eth0
MODEM_FIB=good WAN_FIB=good FORWARD_FIB=good
WAN_IP=192.168.0.21
GF_PRIMARY_POOL_START=172.24.0.100 GF_PRIMARY_POOL_END=172.24.0.249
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
        'link show dev eth0') echo 'eth0: UP';;
        '-4 addr show dev eth0')
            case "$WAN_ADDR" in
                good) echo "inet $WAN_IP/$GF_WAN_PREFIX scope global eth0";;
                wrong) echo 'inet 192.168.1.6/24 scope global eth0';;
                modem) echo 'inet 192.168.0.1/24 scope global eth0';;
                prefix) echo 'inet 192.168.0.21/16 scope global eth0';;
                broadcast) echo 'inet 192.168.0.255/24 scope global eth0';;
                duplicate) printf 'inet %s/24 scope global eth0\ninet 192.168.0.22/24 scope global eth0\n' "$WAN_IP";;
                empty) :;;
                error) return 2;;
            esac;;
        '-4 route show default')
            case "$WAN_ROUTE" in good) echo "default via $GF_UPSTREAM dev eth0";; wrong) echo 'default via 192.168.0.2 dev eth0';; empty) :;; esac;;
        "-4 route get $GF_UPSTREAM from $WAN_IP")
            case "$MODEM_FIB" in good) echo "$GF_UPSTREAM dev eth0";; via) echo '192.168.0.1 via 192.168.0.2 dev eth0';; error) return 2;; esac;;
        "-4 route get 1.1.1.1 from $WAN_IP"|"-4 route get 8.8.8.8 from $WAN_IP")
            case "$WAN_FIB" in good) echo "$4 via $GF_UPSTREAM dev eth0";; wrong) echo "$4 via 172.24.0.1 dev br-lan";; duplicate) echo "$4 via 192.168.0.1 dev eth0 dev eth0";; error) return 2;; esac;;
        '-4 route get 1.1.1.1 from 172.24.0.2 iif br-lan'|'-4 route get 8.8.8.8 from 172.24.0.2 iif br-lan')
            case "$FORWARD_FIB" in good) echo "$4 from 172.24.0.2 via $GF_UPSTREAM dev eth0 iif br-lan";; wrong) echo "$4 via 192.168.0.2 dev eth0";; error) return 2;; esac;;
        *) return 99;;
    esac
}
gf_owrt_forwarding() { echo "$FORWARD"; }
gf_owrt_firewall_present() { [ "$FW" = 1 ]; }
ping() { [ "$1" = -I ] && [ "$2" = "$WAN_IP" ] || return 2; case "$PING" in good) return 0;; down) return 1;; error) return 2;; esac; }
gf_owrt_control_ready
DEV=ax53ctrl; gf_owrt_control_ready
DEV=eth0; if gf_owrt_control_ready; then exit 1; fi
DEV=eth3
CONTROL_ROUTE=via; if gf_owrt_control_ready; then exit 1; fi; CONTROL_ROUTE=direct
CONTROL_ADDR=bad; if gf_owrt_control_ready; then exit 1; fi; CONTROL_ADDR=good
CONTROL_LINK=master; if gf_owrt_control_ready; then exit 1; fi
CONTROL_LINK=doubletag; if gf_owrt_control_ready; then exit 1; fi; CONTROL_LINK=good
V6=global; if gf_owrt_control_ready; then exit 1; fi; V6=link
[ "$(gf_owrt_primary_state)" = healthy ]
DHCP_LIMIT=149; [ "$(gf_owrt_primary_state)" = not-ready ]; DHCP_LIMIT=150
DHCP_START=90; [ "$(gf_owrt_primary_state)" = not-ready ]; DHCP_START=100
WAN_ADDR=empty; [ "$(gf_owrt_primary_state)" = ready ]
for WAN_ADDR in wrong modem prefix broadcast duplicate error; do
    [ "$(gf_owrt_primary_state)" = not-ready ]
done
WAN_ADDR=good
for WAN_IP in 192.168.0.3 192.168.0.21 192.168.0.87 192.168.0.254; do
    [ "$(gf_owrt_primary_state)" = healthy ]
done
WAN_IP=192.168.0.21
WAN_ROUTE=empty; [ "$(gf_owrt_primary_state)" = ready ]
WAN_ROUTE=wrong; [ "$(gf_owrt_primary_state)" = not-ready ]; WAN_ROUTE=good
PING=down; [ "$(gf_owrt_primary_state)" = upstream-down ]
PING=error; [ "$(gf_owrt_primary_state)" = not-ready ]; PING=good
FORWARD=0; [ "$(gf_owrt_primary_state)" = not-ready ]; FORWARD=1
FW=0; [ "$(gf_owrt_primary_state)" = not-ready ]; FW=1
for MODEM_FIB in via error; do [ "$(gf_owrt_primary_state)" = not-ready ]; done
MODEM_FIB=good
for WAN_FIB in wrong duplicate error; do [ "$(gf_owrt_primary_state)" = not-ready ]; done
WAN_FIB=good
for FORWARD_FIB in wrong error; do [ "$(gf_owrt_primary_state)" = not-ready ]; done
FORWARD_FIB=good
[ "$(gf_owrt_primary_state)" = healthy ]
# A different modem network and prefix must use its actual route/source.
GF_UPSTREAM=10.10.4.1 GF_WAN_NET=10.10.4.0/23 GF_WAN_PREFIX=23 GF_WAN_IP=10.10.5.250
WAN_IP=10.10.5.21
[ "$(gf_owrt_primary_state)" = healthy ]
WAN_IP=$GF_WAN_IP; [ "$(gf_owrt_primary_state)" = not-ready ]
WAN_IP=10.10.4.0; [ "$(gf_owrt_primary_state)" = not-ready ]
WAN_IP=10.10.5.255; [ "$(gf_owrt_primary_state)" = not-ready ]
WAN_IP=10.10.5.21
WAN_DEV=eth1; [ "$(gf_owrt_primary_state)" = not-ready ]
# BusyBox ip without -d falls back cleanly to ip link + /proc/net/vlan/config + sysfs master.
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
    printf 'eth3 | 99 | eth0\n' >> "$GF_OWRT_VLAN_CONFIG"
    if gf_owrt_control_ready; then exit 1; fi
    sed -i '/^eth3 /d' "$GF_OWRT_VLAN_CONFIG"
    DEV=ax53ctrl
    if gf_owrt_control_ready; then exit 1; fi
    printf 'ax53ctrl | 99 | eth1\n' >> "$GF_OWRT_VLAN_CONFIG"
    gf_owrt_control_ready
    sed -i 's/^ax53ctrl | 99/ax53ctrl | 100/' "$GF_OWRT_VLAN_CONFIG"
    if gf_owrt_control_ready; then exit 1; fi
)
echo 'OK: OpenWrt access/trunk control link and fenced DHCP readiness, strict WAN health'
