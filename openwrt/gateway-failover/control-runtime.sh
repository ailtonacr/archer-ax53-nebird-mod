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
# Route listing alone is not the route actually selected by Linux policy
# routing. Verify the modem's direct path, local WAN-sourced Internet path,
# and representative forwarded traffic from the documented AX53 management
# address. This is FIB evidence only, not a proof of firewall/NAT forwarding.
gf_owrt_route_matches() {
    local target="$1" source="$2" incoming="$3" gateway="$4" route
    if [ -n "$incoming" ]; then
        route=$(ip -4 route get "$target" from "$source" iif "$incoming") || return 1
    else
        route=$(ip -4 route get "$target" from "$source") || return 1
    fi
    printf '%s\n' "$route" | awk -v target="$target" -v gateway="$gateway" '
        NR==1 {
            if($1!=target)bad=1
            for(i=1;i<=NF;i++){
                if($i=="dev"){nd++;if($(i+1)!="eth0")bad=1}
                if($i=="via"){ng++;if($(i+1)!=gateway)bad=1}
                if($i=="unreachable"||$i=="prohibit"||$i=="blackhole"||$i=="throw")bad=1
            }
        }
        END{exit !(NR>=1&&nd==1&&ng==(gateway==""?0:1)&&!bad)}'
}
# The primary WAN is DHCP, not a fixed .3. Accept exactly one host
# address in the documented upstream /24. Empty is distinct from malformed.
gf_owrt_wan_address() {
    local addr
    addr=$(ip -4 addr show dev eth0) || return 1
    printf '%s\n' "$addr" | awk '
        $1=="inet" {
            n++; if(split($2,a,"/")!=2 || a[2]!="24" ||
                split(a[1],b,".")!=4 || b[1]!="192" || b[2]!="168" || b[3]!="0" ||
                b[4]!~/^[1-9][0-9]?[0-9]?$/ || b[4]+0<2 || b[4]+0>254)bad=1
            host=a[1]
        }
        END{if(bad||n>1)exit 1;if(n==1)print host}'
}
gf_owrt_primary_state() {
    local dev proto addr route target rc wan_ip
    [ "$(gf_owrt_forwarding)" = 1 ] && gf_owrt_firewall_present || { echo not-ready; return; }
    # Documented VM103 topology: eth0 is the hypervisor-tagged WAN.
    dev=$(uci -q get network.wan.device) || dev=$(uci -q get network.wan.ifname) || { echo not-ready; return; }
    [ "$dev" = eth0 ] || { echo not-ready; return; }
    proto=$(uci -q get network.wan.proto) || { echo not-ready; return; }
    case "$proto" in dhcp|static) ;; *) echo not-ready; return;; esac
    addr=$(ip -4 addr show dev br-lan) || { echo not-ready; return; }
    printf '%s\n' "$addr" | awk '$1=="inet"{n++;if($2!="172.24.0.1/24")bad=1}END{exit !(n==1&&!bad)}' || { echo not-ready; return; }
    ip link show dev "$dev" >/dev/null || { echo not-ready; return; }
    wan_ip=$(gf_owrt_wan_address) || { echo not-ready; return; }
    # No lease permits a WAN-only trial, not reconnecting LAN1.
    [ -n "$wan_ip" ] || { echo ready; return; }
    route=$(ip -4 route show default) || { echo not-ready; return; }
    [ -n "$route" ] || { echo ready; return; }
    printf '%s\n' "$route" | awk -v d="$dev" '
        $1=="default"{n++;for(i=2;i<NF;i++){if($i=="via"&&$(i+1)=="192.168.0.1")gw=1;if($i=="dev"&&$(i+1)==d)dev=1}}
        END{exit !(n==1&&gw&&dev)}' || { echo not-ready; return; }
    gf_owrt_route_matches 192.168.0.1 "$wan_ip" "" "" || { echo not-ready; return; }
    if ping -I "$wan_ip" -c 1 -W 1 192.168.0.1 >/dev/null 2>&1; then :
    else rc=$?; [ "$rc" -eq 1 ] && echo upstream-down || echo not-ready; return; fi
    for target in 1.1.1.1 8.8.8.8; do
        gf_owrt_route_matches "$target" "$wan_ip" "" 192.168.0.1 &&
            gf_owrt_route_matches "$target" 172.24.0.2 br-lan 192.168.0.1 || { echo not-ready; return; }
        if ping -I "$wan_ip" -c 1 -W 1 "$target" >/dev/null 2>&1; then
            [ "$(gf_owrt_wan_address)" = "$wan_ip" ] || { echo not-ready; return; }
            echo healthy; return
        else rc=$?; [ "$rc" -eq 1 ] || { echo not-ready; return; }; fi
    done
    echo upstream-down
}
