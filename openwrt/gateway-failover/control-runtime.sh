# Read-only OpenWrt control-link and native primary readiness checks.
# Discovers OpenWrt's own active WAN interface, address, prefix, and upstream
# gateway dynamically from native Linux routes/interfaces and UCI — completely
# decoupled from AX53's contingency WAN profile.

gf_owrt_monotonic_ms() {
    awk '{split($1,t,"."); printf "%.0f\n", t[1]*1000+substr(t[2] "000",1,3)}' \
        "${GF_OWRT_CLOCK_FILE:-/proc/uptime}"
}

gf_owrt_link_check() {
    local dev="$1" link vlan_cfg="${GF_OWRT_VLAN_CONFIG:-/proc/net/vlan/config}" vlan_dir="${GF_OWRT_VLAN_DIR:-/proc/net/vlan}" sys_net="${GF_OWRT_SYS_NET:-/sys/class/net}"
    if link=$(ip -d link show dev "$dev" 2>/dev/null); then
        if [ "$dev" = ax53ctrl ]; then
            printf '%s\n' "$link" | grep -Eq "vlan .*id $GF_CONTROL_VID([[:space:]]|$)" || return 1
        elif printf '%s\n' "$link" | grep -Eq 'vlan .*id [0-9]'; then
            return 1
        fi
    else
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

gf_owrt_wan_device() {
    local dev
    dev=$(uci -q get network.wan.device 2>/dev/null) || dev=$(uci -q get network.wan.ifname 2>/dev/null) || return 1
    case "$dev" in
        ''|br-lan|lo|ax53ctrl|"$GF_CONTROL_IF"|*[!A-Za-z0-9_.-]*) return 1;;
    esac
    [ "${#dev}" -le 15 ] || return 1
    printf '%s\n' "$dev"
}

# Validate OpenWrt's discovered WAN CIDR (ip/prefix) against local invariants:
# valid usable unicast IPv4 host, prefix 8..30, non-overlapping with LAN
# 172.24.0.0/24 or control /30. Does NOT depend on AX53's WAN IP or static profile.
gf_owrt_wan_cidr() {
    local dev="$1" addr cidr
    addr=$(ip -4 addr show dev "$dev" 2>/dev/null) || return 1
    cidr=$(printf '%s\n' "$addr" | LC_ALL=C awk -v control="${GF_CONTROL_IP:-}" '
        function oct(s){return s~/^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,i){if(split(s,a,".")!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        function overlap(a,b,c,d){return a<=d && c<=b}
        $1=="inet" { n++; cidr=$2 }
        END {
            if(n==0) exit 0
            if(n>1) exit 1
            if(split(cidr,p,"/")!=2) exit 1
            ip=p[1]; pre=p[2]
            if(!ipv4(ip) || pre!~/^[1-9][0-9]?$/ || pre+0<8 || pre+0>30) exit 1
            split(ip,a,".")
            if(a[1]==0 || a[1]==127 || a[1]>=224 || (a[1]==169 && a[2]==254)) exit 1
            size=2^(32-pre); w=num(ip); lo=int(w/size)*size; hi=lo+size-1
            if(w<=lo || w>=hi) exit 1
            if(overlap(lo,hi,num("172.24.0.0"),num("172.24.0.255"))) exit 1
            if(control!="" && ipv4(control)){
                c=int(num(control)/4)*4
                if(overlap(lo,hi,c,c+3)) exit 1
            }
            print ip "/" pre
        }') || return 1
    [ -z "$cidr" ] || printf '%s\n' "$cidr"
}

# Discover OpenWrt's own default gateway on its WAN interface.
gf_owrt_default_gateway() {
    local dev="$1" wan_cidr="$2" route gw
    route=$(ip -4 route show default 2>/dev/null) || return 1
    [ -n "$route" ] || return 0
    gw=$(printf '%s\n' "$route" | LC_ALL=C awk -v d="$dev" -v cidr="$wan_cidr" '
        function oct(s){return s~/^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,i){if(split(s,a,".")!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        $1=="default" {
            for(i=2;i<=NF;i++){
                if($i=="dev" && $(i+1)==d){
                    matched++
                    for(j=2;j<=NF;j++) if($j=="via") { ng++; gw=$(j+1) }
                }
            }
        }
        NF>0 && $1!="default" { bad=1 }
        END {
            if(bad || matched==0) exit 1
            if(matched>1 || ng!=1 || !ipv4(gw)) exit 1
            split(cidr,p,"/"); ip=p[1]; pre=p[2]+0
            size=2^(32-pre); w=num(ip); g=num(gw); lo=int(w/size)*size; hi=lo+size-1
            if(g==w || g<=lo || g>=hi) exit 1
            print gw
        }') || return 1
    printf '%s\n' "$gw"
}

gf_owrt_route_matches() {
    local target="$1" source="$2" incoming="$3" gateway="$4" dev="${5:-eth0}" route
    if [ -n "$incoming" ]; then
        route=$(ip -4 route get "$target" from "$source" iif "$incoming") || return 1
    else
        route=$(ip -4 route get "$target" from "$source") || return 1
    fi
    printf '%s\n' "$route" | awk -v target="$target" -v gateway="$gateway" -v d="$dev" '
        NR==1 {
            if($1!=target)bad=1
            for(i=1;i<=NF;i++){
                if($i=="dev"){nd++;if($(i+1)!=d)bad=1}
                if($i=="via"){ng++;if($(i+1)!=gateway)bad=1}
                if($i=="unreachable"||$i=="prohibit"||$i=="blackhole"||$i=="throw")bad=1
            }
        }
        END{exit !(NR>=1&&nd==1&&ng==(gateway==""?0:1)&&!bad)}'
}

# Read OpenWrt's own active LAN DHCP pool from UCI (optional operational info;
# if GF_PRIMARY_POOL_START/END happen to be configured locally, also checks match).
gf_owrt_lan_pool() {
    local start limit expected_start expected_end
    start=$(uci -q get dhcp.lan.start 2>/dev/null) || return 1
    limit=$(uci -q get dhcp.lan.limit 2>/dev/null) || return 1
    expected_start=${GF_PRIMARY_POOL_START:-}
    expected_end=${GF_PRIMARY_POOL_END:-}
    LC_ALL=C awk -v s="$start" -v n="$limit" -v first="$expected_start" -v last="$expected_end" '
        BEGIN{
            if(!(s~/^[1-9][0-9]?[0-9]?$/ && n~/^[1-9][0-9]?[0-9]?$/ && s+n-1<=254)) exit 1
            lo=sprintf("172.24.0.%d", s); hi=sprintf("172.24.0.%d", s+n-1)
            if(first!="" && last!="" && (lo!=first || hi!=last)) exit 1
            printf "%s-%s\n", lo, hi
        }' </dev/null
}

gf_owrt_health_profile_load() {
    local row
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$(wc -c < "$1")" -le 1024 ] || return 1
    row=$(LC_ALL=C awk -F= '
        /^#/ || /^$/ {next}
        NF!=2 || $1!~/^(primary_pool_start|primary_pool_end|fallback_pool_start|fallback_pool_end)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2}
        function host(s,a){return s~/^172[.]24[.]0[.](0|[1-9][0-9]?[0-9]?)$/ && split(s,a,".")==4 && a[4]>0 && a[4]<255}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        END {
            if(bad||!seen["primary_pool_start"]||!seen["primary_pool_end"]||
                !seen["fallback_pool_start"]||!seen["fallback_pool_end"]||
                !host(v["primary_pool_start"])||!host(v["primary_pool_end"])||
                !host(v["fallback_pool_start"])||!host(v["fallback_pool_end"]))exit 1
            p0=num(v["primary_pool_start"]);p1=num(v["primary_pool_end"])
            f0=num(v["fallback_pool_start"]);f1=num(v["fallback_pool_end"])
            if(v["primary_pool_start"]!="172.24.0.100"||v["primary_pool_end"]!="172.24.0.249"||
                v["fallback_pool_start"]!="172.24.0.60"||v["fallback_pool_end"]!="172.24.0.89"||
                p0>p1||f0>f1||(p0<=f1&&f0<=p1))exit 1
            print v["primary_pool_start"],v["primary_pool_end"],v["fallback_pool_start"],v["fallback_pool_end"]
        }' "$1") || return 1
    set -- $row
    [ "$#" -eq 4 ] || return 1
    GF_PRIMARY_POOL_START=$1 GF_PRIMARY_POOL_END=$2 GF_POOL_START=$3 GF_POOL_END=$4
    return 0
}

gf_owrt_pool_compatible() {
    local primary
    primary=$(gf_owrt_lan_pool) || return 1
    [ -n "${GF_POOL_START:-}" ] && [ -n "${GF_POOL_END:-}" ] || return 0
    LC_ALL=C awk -F'[-.]' -v p="$primary" -v f0="$GF_POOL_START" -v f1="$GF_POOL_END" '
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        BEGIN{
            split(p,r,"-");if(length(r)!=2)exit 1
            p0=num(r[1]);p1=num(r[2]);a=num(f0);b=num(f1)
            exit !(p0<=p1&&a<=b&&(p1<a||b<p0))
        }' </dev/null
}

gf_owrt_operational_info() {
    local dev cidr="none" gw="none" pool="none"
    if dev=$(gf_owrt_wan_device 2>/dev/null); then
        cidr=$(gf_owrt_wan_cidr "$dev" 2>/dev/null) || cidr=invalid
        [ -n "$cidr" ] || cidr=none
        if [ "$cidr" != none ] && [ "$cidr" != invalid ]; then
            gw=$(gf_owrt_default_gateway "$dev" "$cidr" 2>/dev/null) || gw=none
            [ -n "$gw" ] || gw=none
        fi
    fi
    pool=$(gf_owrt_lan_pool 2>/dev/null) || pool=none
    printf 'wan=%s,gw=%s,pool=%s\n' "$cidr" "$gw" "$pool"
}

gf_owrt_primary_state_legacy() {
    local dev proto addr wan_cidr wan_ip gw rc
    [ "$(gf_owrt_forwarding)" = 1 ] && gf_owrt_firewall_present &&
        gf_owrt_pool_compatible || { echo not-ready; return; }
    dev=$(gf_owrt_wan_device) || { echo not-ready; return; }
    proto=$(uci -q get network.wan.proto) || { echo not-ready; return; }
    case "$proto" in dhcp|static|pppoe) ;; *) echo not-ready; return;; esac
    addr=$(ip -4 addr show dev br-lan) || { echo not-ready; return; }
    printf '%s\n' "$addr" | awk '$1=="inet"{n++;if($2!="172.24.0.1/24")bad=1}END{exit !(n==1&&!bad)}' || { echo not-ready; return; }
    ip link show dev "$dev" >/dev/null 2>&1 || { echo not-ready; return; }
    wan_cidr=$(gf_owrt_wan_cidr "$dev") || { echo not-ready; return; }
    # No WAN lease yet permits an isolated WAN trial, not reconnecting LAN1.
    [ -n "$wan_cidr" ] || { echo ready; return; }
    wan_ip=${wan_cidr%/*}
    gw=$(gf_owrt_default_gateway "$dev" "$wan_cidr") || { echo not-ready; return; }
    [ -n "$gw" ] || { echo ready; return; }
    gf_owrt_route_matches "$gw" "$wan_ip" "" "" "$dev" || { echo not-ready; return; }
    gf_owrt_route_matches 1.1.1.1 "$wan_ip" "" "$gw" "$dev" &&
        gf_owrt_route_matches 1.1.1.1 172.24.0.2 br-lan "$gw" "$dev" ||
        { echo not-ready; return; }
    if ping -I "$wan_ip" -c 1 -W 1 1.1.1.1 >/dev/null 2>&1; then :
    else rc=$?; [ "$rc" -eq 1 ] && echo upstream-down || echo not-ready; return; fi
    [ "$(gf_owrt_wan_cidr "$dev")" = "$wan_cidr" ] || { echo not-ready; return; }
    echo healthy
}

# Runtime service readiness without contacting an external DNS server.
# A listener is a readiness signal, not end-to-end DHCP/DNS proof.
gf_owrt_lan_services_ready() {
    pidof dnsmasq >/dev/null 2>&1 || return 1
    LC_ALL=C awk '
        FNR==1 {next}
        $2~/^(00000000|010018AC):0035$/ {dns=1}
        $2~/^(00000000|010018AC):0043$/ {dhcp=1}
        END {exit !(dns&&dhcp)}
    ' "${GF_OWRT_UDP_TABLE:-/proc/net/udp}" &&
    LC_ALL=C awk '
        $2~/^(00000000|010018AC):0035$/ && $4=="0A" {dns=1}
        END {exit !dns}
    ' "${GF_OWRT_TCP_TABLE:-/proc/net/tcp}"
}

gf_owrt_primary_state() {
    local state forwarding
    gf_owrt_pool_compatible || { echo not-ready; return; }
    forwarding=$(gf_owrt_forwarding) || { echo not-ready; return; }
    case "$forwarding" in
        0) echo degraded; return;;
        1) ;;
        *) echo not-ready; return;;
    esac
    gf_owrt_firewall_present || { echo degraded; return; }
    gf_owrt_lan_services_ready || { echo degraded; return; }
    state=$(gf_owrt_primary_state_legacy) || { echo not-ready; return; }
    printf '%s\n' "$state"
}
