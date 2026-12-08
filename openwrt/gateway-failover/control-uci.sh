#!/bin/sh
# Produce reviewable UCI fragments, never apply them. The OpenWrt trunk
# device is explicit; VM/bridge VLAN membership must be prepared separately.
set -eu
[ "$#" -eq 2 ] || [ "$#" -eq 3 ] || { echo "usage: $0 BOARD_CONF DEVICE [trunk|access]" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
. "$here/../../mods/020-managed-switch-files/usr/lib/gateway-failover/control-profile.sh"
gf_control_load "$1"
case "$2" in ''|*[!a-zA-Z0-9_.-]*) exit 2;; esac
[ "${#2}" -le 15 ] || exit 2
# In Proxmox access mode the virtual NIC is already tagged at vmbr0.
# Never create another 802.1Q layer on that NIC.
mode=${3:-trunk}
printf '%s\n' '# network fragment -- merge only after checking existing devices and sections.'
case "$mode" in
    trunk)
        device=ax53ctrl
        cat <<UCI
config device 'ax53_control_device'
    option type '8021q'
    option ifname '$2'
    option vid '$GF_CONTROL_VID'
    option name 'ax53ctrl'
UCI
        ;;
    access)
        case "$2" in eth[3-9]|eth[1-9][0-9]) ;; *) exit 2;; esac
        device=$2
        ;;
    *) exit 2;;
esac
cat <<UCI
config interface 'ax53_control'
    option device '$device'
    option proto 'static'
    option ipaddr '$GF_PEER_IP'
    option netmask '255.255.255.252'
    option delegate '0'

# firewall fragment -- dedicated zone, no forwarding or WAN/LAN exposure.
config zone 'ax53_control_zone'
    option name 'ax53ctrl'
    list network 'ax53_control'
    option input 'REJECT'
    option output 'ACCEPT'
    option forward 'REJECT'
config rule 'ax53_control_health'
    option name 'AX53 control VLAN health'
    option src 'ax53ctrl'
    option src_ip '$GF_CONTROL_IP'
    list proto 'tcp'
    list proto 'udp'
    option dest_ip '$GF_PEER_IP'
    option dest_port '18765'
    option family 'ipv4'
    option target 'ACCEPT'
config rule 'ax53_control_ping'
    option name 'AX53 control reachability'
    option src 'ax53ctrl'
    option src_ip '$GF_CONTROL_IP'
    option proto 'icmp'
    list icmp_type 'echo-request'
    option family 'ipv4'
    option target 'ACCEPT'
UCI
