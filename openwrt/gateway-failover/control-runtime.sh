# Read-only OpenWrt control-link and primary readiness checks.
# The Proxmox access NIC's actual VID must be independently qualified.
gf_owrt_control_ready() {
    local dev addr link route
    dev=$(uci -q get network.ax53_control.device) || return 1
    case "$dev" in ax53ctrl|eth[3-9]|eth[1-9][0-9]) ;; *) return 1;; esac
    link=$(ip -d link show dev "$dev") || return 1
    if [ "$dev" = ax53ctrl ]; then
        printf '%s\n' "$link" | grep -Eq "vlan .*id $GF_CONTROL_VID([[:space:]]|$)" || return 1
    elif printf '%s\n' "$link" | grep -Eq 'vlan .*id [0-9]'; then
        return 1
    fi
    # The control interface is not a member of a production bridge.
    if printf '%s\n' "$link" | grep -Eq '(^|[[:space:]])master[[:space:]]'; then return 1; fi
    addr=$(ip -4 addr show dev "$dev") || return 1
    printf '%s\n' "$addr" | awk -v a="$GF_PEER_IP/30" '$1=="inet"{n++;if($2!=a)bad=1}END{exit !(n==1&&!bad)}' || return 1
    addr=$(ip -6 addr show dev "$dev") || return 1
    # Link-local IPv6 may exist; no delegated/global address is permitted.
    printf '%s\n' "$addr" | awk '$1=="inet6" && $0!~/scope link([[:space:]]|$)/{bad=1}END{exit bad}' || return 1
    route=$(ip -4 route get "$GF_CONTROL_IP" from "$GF_PEER_IP") || return 1
    printf '%s\n' "$route" | awk -v d="$dev" -v a="$GF_CONTROL_IP" '
        NR==1 && $1==a {for(i=1;i<NF;i++){if($i=="via")bad=1;if($i=="dev" && $(i+1)==d)ok=1}}
        END{exit !(ok&&!bad)}'
}
gf_owrt_forwarding() { cat /proc/sys/net/ipv4/ip_forward; }
gf_owrt_firewall_present() {
    { command -v nft >/dev/null && nft list chain inet fw4 forward >/dev/null 2>&1 &&
      nft list chain inet fw4 srcnat >/dev/null 2>&1; } ||
    { command -v iptables >/dev/null && iptables -S FORWARD >/dev/null 2>&1 &&
      iptables -t nat -S POSTROUTING >/dev/null 2>&1; }
}
gf_owrt_primary_state() {
    local dev proto addr route target rc
    [ "$(gf_owrt_forwarding)" = 1 ] && gf_owrt_firewall_present || { echo not-ready; return; }
    # Documented VM103 topology: eth0 is the hypervisor-tagged WAN.
    dev=$(uci -q get network.wan.device) || dev=$(uci -q get network.wan.ifname) || { echo not-ready; return; }
    [ "$dev" = eth0 ] || { echo not-ready; return; }
    proto=$(uci -q get network.wan.proto) || { echo not-ready; return; }
    case "$proto" in dhcp|static) ;; *) echo not-ready; return;; esac
    addr=$(ip -4 addr show dev br-lan) || { echo not-ready; return; }
    printf '%s\n' "$addr" | awk '$1=="inet"{n++;if($2!="172.24.0.1/24")bad=1}END{exit !(n==1&&!bad)}' || { echo not-ready; return; }
    ip link show dev "$dev" >/dev/null || { echo not-ready; return; }
    addr=$(ip -4 addr show dev "$dev") || { echo not-ready; return; }
    # During fencing, DHCP may have expired. "ready" permits a WAN-only
    # trial; it does NOT authorize reconnecting LAN1 or claim Internet.
    if ! printf '%s\n' "$addr" | grep -Eq '^[[:space:]]*inet[[:space:]]'; then echo ready; return; fi
    printf '%s\n' "$addr" | awk '$1=="inet"{n++;if($2!="192.168.0.3/24")bad=1}END{exit !(n==1&&!bad)}' || { echo not-ready; return; }
    route=$(ip -4 route show default) || { echo not-ready; return; }
    [ -n "$route" ] || { echo ready; return; }
    printf '%s\n' "$route" | awk -v d="$dev" '
        $1=="default"{n++;for(i=2;i<NF;i++){if($i=="via"&&$(i+1)=="192.168.0.1")gw=1;if($i=="dev"&&$(i+1)==d)dev=1}}
        END{exit !(n==1&&gw&&dev)}' || { echo not-ready; return; }
    if ping -I 192.168.0.3 -c 1 -W 1 192.168.0.1 >/dev/null 2>&1; then :
    else rc=$?; [ "$rc" -eq 1 ] && echo upstream-down || echo not-ready; return; fi
    for target in 1.1.1.1 8.8.8.8; do
        if ping -I 192.168.0.3 -c 1 -W 1 "$target" >/dev/null 2>&1; then echo healthy; return
        else rc=$?; [ "$rc" -eq 1 ] || { echo not-ready; return; }; fi
    done
    echo upstream-down
}
