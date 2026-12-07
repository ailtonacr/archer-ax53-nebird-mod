# Read-only OpenWrt control-link and primary readiness checks.
# The Proxmox access NIC's actual VID must be independently qualified.
gf_owrt_link_check() {
    local dev="$1" link vlan_cfg="${GF_OWRT_VLAN_CONFIG:-/proc/net/vlan/config}" vlan_dir="${GF_OWRT_VLAN_DIR:-/proc/net/vlan}" sys_net="${GF_OWRT_SYS_NET:-/sys/class/net}"
    if link=$(ip -d link show dev "$dev" 2>/dev/null); then
        if [ "$dev" = ax53ctrl ]; then
            printf '%s\n' "$link" | grep -Eq "vlan .*id $GF_CONTROL_VID([[:space:]]|$)" || return 1
        elif printf '%s\n' "$link" | grep -Eq 'vlan .*id [0-9]'; then
            return 1
        fi
    else
        # OpenWrt BusyBox ip lacks -d; fall back to ip link + kernel VLAN/sysfs state.
        link=$(ip link show dev "$dev" 2>/dev/null) || return 1
        if [ "$dev" = ax53ctrl ]; then
            [ -r "$vlan_cfg" ] || return 1
            LC_ALL=C awk -F'|' -v d="$dev" -v v="$GF_CONTROL_VID" '
                { for(i=1;i<=3;i++) gsub(/^[ \t]+|[ \t]+$/,"",$i) }
                NR>2 && NF==3 && $1==d { n++; if($2!=v) bad=1 }
                END { exit !(n==1 && !bad) }' "$vlan_cfg" || return 1
        else
            [ ! -e "$vlan_dir/$dev" ] && [ ! -L "$vlan_dir/$dev" ] || return 1
            if [ -r "$vlan_cfg" ]; then
                LC_ALL=C awk -F'|' -v d="$dev" '
                    { gsub(/^[ \t]+|[ \t]+$/,"",$1) }
                    NR>2 && NF==3 && $1==d { bad=1 }
                    END { exit bad }' "$vlan_cfg" || return 1
            fi
        fi
    fi
    # The control interface is not a member of a production bridge.
    if printf '%s\n' "$link" | grep -Eq '(^|[[:space:]])master[[:space:]]'; then return 1; fi
    [ ! -e "$sys_net/$dev/master" ] && [ ! -L "$sys_net/$dev/master" ] || return 1
}
gf_owrt_control_ready() {
    local dev addr route
    dev=$(uci -q get network.ax53_control.device) || return 1
    case "$dev" in ax53ctrl|eth[3-9]|eth[1-9][0-9]) ;; *) return 1;; esac
    gf_owrt_link_check "$dev" || return 1
    addr=$(ip -4 addr show dev "$dev") || return 1
    printf '%s\n' "$addr" | awk -v a="$GF_PEER_IP/30" '$1=="inet"{n++;if($2!=a)bad=1}END{exit !(n==1&&!bad)}' || return 1
    addr=$(ip -6 addr show dev "$dev") || return 1
    # Link-local IPv6 may exist; no delegated/global address is permitted.
    printf '%s\n' "$addr" | awk '$1=="inet6" && $0!~/scope link([[:space:]]|$)/{bad=1}END{exit bad}' || return 1
    route=$(ip -4 route get "$GF_CONTROL_IP" from "$GF_PEER_IP") || return 1
    printf '%s\n' "$route" | awk -v d="$dev" -v a="$GF_CONTROL_IP" '
        NR==1 {
            if($1!=a)bad=1
            for(i=1;i<=NF;i++){
                if($i=="via"||$i=="unreachable"||$i=="prohibit"||$i=="blackhole")bad=1
                if($i=="dev"){nd++;if($(i+1)!=d)bad=1}
            }
        }
        END{exit !(NR>=1&&nd==1&&!bad)}'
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
# Accept exactly one usable host address in the configured upstream.
# Empty is distinct from malformed.
gf_owrt_wan_address() {
    local addr host
    addr=$(ip -4 addr show dev eth0) || return 1
    host=$(printf '%s\n' "$addr" | awk -v prefix="$GF_WAN_PREFIX" '
        $1=="inet"{n++;if(split($2,a,"/")!=2||a[2]!=prefix)bad=1;host=a[1]}
        END{if(bad||n>1)exit 1;if(n==1)print host}') || return 1
    [ -n "$host" ] || return 0
    gf_upstream_address_valid "$host" || return 1
    printf '%s\n' "$host"
}

# Refuse to report readiness when the configured primary pool no longer
# matches UCI. No modification of DHCP or any other OpenWrt service.
gf_owrt_pool_matches() {
    local start limit
    start=$(uci -q get dhcp.lan.start) || return 1
    limit=$(uci -q get dhcp.lan.limit) || return 1
    LC_ALL=C awk -v s="$start" -v n="$limit" -v first="$GF_PRIMARY_POOL_START" -v last="$GF_PRIMARY_POOL_END" '
        BEGIN{exit !(s~/^[1-9][0-9]?[0-9]?$/&&n~/^[1-9][0-9]?[0-9]?$/&&
            s+n-1<=254&&first==sprintf("172.24.0.%d",s)&&last==sprintf("172.24.0.%d",s+n-1))}' </dev/null
}
gf_owrt_primary_state() {
    local dev proto addr route target rc wan_ip
    [ "$(gf_owrt_forwarding)" = 1 ] && gf_owrt_firewall_present && gf_owrt_pool_matches || { echo not-ready; return; }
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
    printf '%s\n' "$route" | awk -v d="$dev" -v gateway="$GF_UPSTREAM" '
        $1=="default"{
            n++;for(i=2;i<=NF;i++){
                if($i=="via"){ng++;if($(i+1)!=gateway)bad=1}
                if($i=="dev"){nd++;if($(i+1)!=d)bad=1}
            }
        }
        NF>0 && $1!="default"{bad=1}
        END{exit !(n==1&&ng==1&&nd==1&&!bad)}' || { echo not-ready; return; }
    gf_owrt_route_matches "$GF_UPSTREAM" "$wan_ip" "" "" || { echo not-ready; return; }
    if ping -I "$wan_ip" -c 1 -W 1 "$GF_UPSTREAM" >/dev/null 2>&1; then :
    else rc=$?; [ "$rc" -eq 1 ] && echo upstream-down || echo not-ready; return; fi
    for target in 1.1.1.1 8.8.8.8; do
        gf_owrt_route_matches "$target" "$wan_ip" "" "$GF_UPSTREAM" &&
            gf_owrt_route_matches "$target" 172.24.0.2 br-lan "$GF_UPSTREAM" || { echo not-ready; return; }
        if ping -I "$wan_ip" -c 1 -W 1 "$target" >/dev/null 2>&1; then
            [ "$(gf_owrt_wan_address)" = "$wan_ip" ] || { echo not-ready; return; }
            echo healthy; return
        else rc=$?; [ "$rc" -eq 1 ] || { echo not-ready; return; }; fi
    done
    echo upstream-down
}
