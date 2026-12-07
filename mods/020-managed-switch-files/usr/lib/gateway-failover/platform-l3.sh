# IPv4 fallback implementation. Only the qualified platform may call these.
# Stock DHCP/DNS/RA and WAN management must remain disabled; the board
# qualification checks that independently. No persistent vendor UCI changes.
GF_LAN=br-lan
GF_WAN=eth1.4094
GF_GW=172.24.0.1
GF_NET=172.24.0.0/24
GF_WAN_MODE=static
GF_UPSTREAM=
GF_WAN_PREFIX=
GF_WAN_NET=
# All upstream values are required from the explicit profile before use
# (either static IPv4/prefix/gateway or all three set to "dhcp").
GF_TABLE=203
GF_RULE=10303
GF_LEGACY_DNS=
GF_RUN="${GF_RUN_ROOT:-/var/run}/ax53-fallback"
gf_ip() { ip "$@"; }
gf_ipt() { iptables "$@"; }
gf_forwarding_get() { cat /proc/sys/net/ipv4/ip_forward; }
gf_forwarding_set() {
    case "$1" in 0|1) ;; *) return 1;; esac
    printf '%s\n' "$1" > /proc/sys/net/ipv4/ip_forward
}
# Read errors must not be interpreted as empty routing state. The known
# iproute2 missing-table error is the only nonzero response accepted as empty.
gf_table_read() {
    local output
    if output=$(LC_ALL=C gf_ip -4 route show table "$GF_TABLE" 2>&1); then
        printf '%s\n' "$output"
    else
        case "$output" in
            'Error: ipv4: FIB table does not exist.'|'Error: ipv4: FIB table does not exist.
Dump terminated') return 0;;
            *) return 1;;
        esac
    fi
}
gf_rules_read() { gf_ip -4 rule show; }
gf_rule_at() {
    local rules="$1" priority="$2"
    printf '%s\n' "$rules" | awk -v p="$priority:" '$1==p {print}'
}
gf_rule_matches() {
    local rule="$1" priority="$2" source="$3"
    printf '%s\n' "$rule" | awk -v p="$priority:" -v src="$source" -v table="$GF_TABLE" '
        BEGIN {short=src; sub(/\/32$/,"",short)}
        NF==5 && $1==p && $2=="from" && ($3==src || $3==short) &&
        $4=="lookup" && $5==table {n++}
        END {exit !(NR==1 && n==1)}'
}
gf_rule_remove() {
    local priority="$1" source="$2" rules entry
    rules=$(gf_rules_read) || return 1
    entry=$(gf_rule_at "$rules" "$priority") || return 1
    [ -n "$entry" ] || return 0
    gf_rule_matches "$entry" "$priority" "$source" || return 1
    gf_ip -4 rule del priority "$priority" from "$source" lookup "$GF_TABLE" || return 1
    rules=$(gf_rules_read) || return 1
    [ -z "$(gf_rule_at "$rules" "$priority")" ]
}
gf_routing_off() {
    local table rules
    table=$(gf_table_read) || return 1
    rules=$(gf_rules_read) || return 1
    [ -z "$table" ] && [ -z "$(gf_rule_at "$rules" "$GF_RULE")" ] &&
        [ -z "$(gf_rule_at "$rules" "$((GF_RULE+1))")" ]
}
gf_route_remove() {
    local dest="$1" output entry
    shift
    output=$(gf_table_read) || return 1
    entry=$(printf '%s\n' "$output" | awk -v d="$dest" '$1==d {print}')
    [ -n "$entry" ] || return 0
    # The independent ownership gate must have verified every table entry.
    # Delete only the precise route we installed, never flush the whole table.
    [ "$(printf '%s\n' "$entry" | wc -l)" -eq 1 ] || return 1
    gf_ip -4 route del "$dest" "$@" table "$GF_TABLE" || return 1
    output=$(gf_table_read) || return 1
    [ -z "$(printf '%s\n' "$output" | awk -v d="$dest" '$1==d {print}')" ]
}
gf_addr_remove() {
    if gf_has_addr "$1" "$2"; then
        gf_ip addr del "$2" dev "$1" || return 1
    fi
    gf_no_addr "$1" "$2"
}

# Strict data-only profile; the disjoint fallback pool and WAN address must
# be reserved in the actual network before qualification.
gf_l3_load() {
    local f="$1" row
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    row=$(LC_ALL=C awk -F= -v control="${GF_CONTROL_IP:-}" '
        function oct(s) {return s ~ /^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,n,i) {n=split(s,a,".");if(n!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a) {split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        function dotted(n) {return sprintf("%d.%d.%d.%d",int(n/16777216),int(n/65536)%256,int(n/256)%256,n%256)}
        function within(n,lo,hi) {return n>=lo && n<=hi}
        function overlap(a,b,c,d) {return a<=d && c<=b}
        function host(s,p,a) {split(s,a,".");return ipv4(s) && index(s,p)==1 && a[4]>0 && a[4]<255}
        function private(lo,hi) {
            return (lo>=num("10.0.0.0")&&hi<=num("10.255.255.255")) ||
                   (lo>=num("172.16.0.0")&&hi<=num("172.31.255.255")) ||
                   (lo>=num("192.168.0.0")&&hi<=num("192.168.255.255"))
        }
        function safe_dns(s,a) {
            if(!ipv4(s))return 0
            split(s,a,".")
            return !(a[1]==0||a[1]==127||a[1]>=224||(a[1]==169&&a[2]==254)||
                (a[1]==100&&a[2]>=64&&a[2]<=127)||(a[1]==172&&a[2]>=24&&a[2]<=31))
        }
        /^#/ || /^$/ {next}
        NF!=2 || $1 !~ /^(wan_ip|wan_prefix|upstream_gateway|primary_wan_observed|primary_dhcp_start|primary_dhcp_end|dhcp_start|dhcp_end|dns1|dns2|legacy_dns_alias)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2}
        END {
            if(bad)exit 1
            dhcp_mode=(v["wan_ip"]=="dhcp" && v["wan_prefix"]=="dhcp" && v["upstream_gateway"]=="dhcp")
            if(dhcp_mode){
                if(v["primary_wan_observed"]!="none" && !ipv4(v["primary_wan_observed"]))exit 1
                if(!host(v["primary_dhcp_start"],"172.24.0.") || !host(v["primary_dhcp_end"],"172.24.0.") ||
                   !host(v["dhcp_start"],"172.24.0.") || !host(v["dhcp_end"],"172.24.0.") ||
                   !safe_dns(v["dns1"]) || !safe_dns(v["dns2"]) || v["dns1"]==v["dns2"])exit 1
                if(v["legacy_dns_alias"]!="" && v["legacy_dns_alias"]!="none" && v["legacy_dns_alias"]!="172.24.0.53")exit 1
                if(v["legacy_dns_alias"]=="")v["legacy_dns_alias"]="none"
                a=num(v["dhcp_start"]);b=num(v["dhcp_end"]);ps=num(v["primary_dhcp_start"]);pe=num(v["primary_dhcp_end"])
                if(a>b||ps>pe||overlap(a,b,ps,pe)||a<num("172.24.0.3")||
                    within(num("172.24.0.53"),a,b)||within(num("172.24.0.113"),a,b)||within(num("172.24.0.200"),a,b))exit 1
                if(control!=""){
                    if(!ipv4(control))exit 1
                    c=int(num(control)/4)*4
                    if(within(num(v["dns1"]),c,c+3)||within(num(v["dns2"]),c,c+3))exit 1
                }
                print "dhcp","dhcp","dhcp","dhcp",v["primary_wan_observed"],v["primary_dhcp_start"],v["primary_dhcp_end"],v["dhcp_start"],v["dhcp_end"],v["dns1"],v["dns2"],v["legacy_dns_alias"]
                exit 0
            }
            if(!ipv4(v["wan_ip"]) || !ipv4(v["upstream_gateway"]) ||
                v["wan_prefix"]!~/^[1-9][0-9]?$/ || v["wan_prefix"]+0<8 || v["wan_prefix"]+0>30)exit 1
            size=2^(32-v["wan_prefix"]);w=num(v["wan_ip"]);g=num(v["upstream_gateway"])
            lo=int(w/size)*size;hi=lo+size-1
            if(!private(lo,hi)||w<=lo||w>=hi||g<=lo||g>=hi||g==w ||
                overlap(lo,hi,num("172.24.0.0"),num("172.31.255.255")) ||
                overlap(lo,hi,num("192.168.10.0"),num("192.168.10.255")))exit 1
            if(control!=""){
                if(!ipv4(control))exit 1
                c=int(num(control)/4)*4
                if(overlap(lo,hi,c,c+3))exit 1
            }
            if(v["primary_wan_observed"]!="none"){
                if(!ipv4(v["primary_wan_observed"]))exit 1
                p=num(v["primary_wan_observed"])
                if(p<=lo||p>=hi||p==w||p==g)exit 1
            }
            if(!host(v["primary_dhcp_start"],"172.24.0.") || !host(v["primary_dhcp_end"],"172.24.0.") ||
               !host(v["dhcp_start"],"172.24.0.") || !host(v["dhcp_end"],"172.24.0.") ||
               !safe_dns(v["dns1"]) || !safe_dns(v["dns2"]) || v["dns1"]==v["dns2"] ||
               v["dns1"]==v["wan_ip"] || v["dns2"]==v["wan_ip"])exit 1
            if(v["legacy_dns_alias"]!="" && v["legacy_dns_alias"]!="none" && v["legacy_dns_alias"]!="172.24.0.53")exit 1
            if(v["legacy_dns_alias"]=="")v["legacy_dns_alias"]="none"
            a=num(v["dhcp_start"]);b=num(v["dhcp_end"]);ps=num(v["primary_dhcp_start"]);pe=num(v["primary_dhcp_end"])
            if(a>b||ps>pe||overlap(a,b,ps,pe)||a<num("172.24.0.3")||
                within(num("172.24.0.53"),a,b)||within(num("172.24.0.113"),a,b)||within(num("172.24.0.200"),a,b))exit 1
            if(control!="" && (within(num(v["dns1"]),c,c+3)||within(num(v["dns2"]),c,c+3)))exit 1
            print v["wan_ip"],v["wan_prefix"],dotted(lo) "/" v["wan_prefix"],v["upstream_gateway"],v["primary_wan_observed"],v["primary_dhcp_start"],v["primary_dhcp_end"],v["dhcp_start"],v["dhcp_end"],v["dns1"],v["dns2"],v["legacy_dns_alias"]
        }' "$f") || return 1
    set -- $row
    [ "$#" -eq 12 ] || return 1
    if [ "$1" = dhcp ]; then
        GF_WAN_MODE=dhcp
        GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    else
        GF_WAN_MODE=static
        GF_WAN_IP=$1 GF_WAN_PREFIX=$2 GF_WAN_NET=$3 GF_UPSTREAM=$4
    fi
    GF_PRIMARY_WAN_OBSERVED=$5 GF_PRIMARY_POOL_START=$6 GF_PRIMARY_POOL_END=$7
    GF_POOL_START=$8 GF_POOL_END=$9 GF_DNS1=${10} GF_DNS2=${11} GF_LEGACY_DNS=${12}
    [ "$GF_LEGACY_DNS" != none ] || GF_LEGACY_DNS=
}
# Validate a dynamic WAN DHCP lease against non-overlapping network invariants.
gf_wan_lease_validate() {
    LC_ALL=C awk -v ip="$1" -v prefix="$2" -v gw="$3" -v control="${GF_CONTROL_IP:-}" '
        function oct(s){return s ~ /^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,i){if(split(s,a,".")!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        function dotted(n){return sprintf("%d.%d.%d.%d",int(n/16777216),int(n/65536)%256,int(n/256)%256,n%256)}
        function overlap(a,b,c,d){return a<=d && c<=b}
        BEGIN {
            if(!ipv4(ip) || !ipv4(gw) || prefix !~ /^[1-9][0-9]?$/ || prefix+0<8 || prefix+0>30) exit 1
            split(ip,a,".")
            if(a[1]==0 || a[1]==127 || a[1]>=224 || (a[1]==169 && a[2]==254)) exit 1
            size=2^(32-prefix); w=num(ip); g=num(gw)
            lo=int(w/size)*size; hi=lo+size-1
            if(w<=lo || w>=hi || g<=lo || g>=hi || g==w) exit 1
            if(overlap(lo,hi,num("172.24.0.0"),num("172.31.255.255")) ||
               overlap(lo,hi,num("192.168.10.0"),num("192.168.10.255"))) exit 1
            if(control!=""){
                if(!ipv4(control)) exit 1
                c=int(num(control)/4)*4
                if(overlap(lo,hi,c,c+3)) exit 1
            }
            print dotted(lo) "/" prefix
        }' </dev/null
}
gf_wan_lease_save() {
    local ip="$1" prefix="$2" gw="$3" dns="${4:-}" net tmp
    net=$(gf_wan_lease_validate "$ip" "$prefix" "$gw") || return 1
    mkdir -p "$GF_RUN" || return 1
    tmp=$(mktemp "$GF_RUN/wan.lease.tmp.XXXXXX") || return 1
    if ! printf 'wan_ip=%s\nwan_prefix=%s\nwan_net=%s\nupstream_gateway=%s\ndns=%s\n' \
        "$ip" "$prefix" "$net" "$gw" "$dns" > "$tmp" || ! mv "$tmp" "$GF_RUN/wan.lease"; then
        rm -f "$tmp"; return 1
    fi
}
gf_wan_lease_load() {
    local f="$GF_RUN/wan.lease" row
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    row=$(awk -F= '
        /^$/ {next}
        NF!=2 || $1!~/^(wan_ip|wan_prefix|wan_net|upstream_gateway|dns)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2}
        END {
            if(bad || v["wan_ip"]=="" || v["wan_prefix"]=="" || v["upstream_gateway"]=="") exit 1
            print v["wan_ip"], v["wan_prefix"], v["upstream_gateway"]
        }' "$f") || return 1
    set -- $row
    [ "$#" -eq 3 ] || return 1
    GF_WAN_NET=$(gf_wan_lease_validate "$1" "$2" "$3") || return 1
    GF_WAN_IP="$1" GF_WAN_PREFIX="$2" GF_UPSTREAM="$3"
}
gf_wan_lease_clear() {
    rm -f "$GF_RUN/wan.lease"
    if [ "$GF_WAN_MODE" = dhcp ]; then
        GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    fi
}
gf_l3_wan_active_load() {
    [ "$GF_WAN_MODE" != dhcp ] && return 0
    gf_wan_lease_load
}
gf_l3_wan_dhcp_pid() {
    local pid
    [ -f "$GF_RUN/udhcpc.pid" ] && [ ! -L "$GF_RUN/udhcpc.pid" ] || return 1
    pid=$(cat "$GF_RUN/udhcpc.pid" 2>/dev/null) || return 1
    case "$pid" in ''|0*|*[!0-9]*) return 1;; esac
    [ "$pid" -gt 1 ] && [ -r "/proc/$pid/cmdline" ] || return 1
    tr '\000' '\n' < "/proc/$pid/cmdline" | awk -v s="wan-dhcp.script" '
        $0=="udhcpc" || $0=="/sbin/udhcpc" {u=1}
        index($0, s)>0 {cb=1}
        END {exit !(u && cb)}' || return 1
    printf '%s\n' "$pid"
}
gf_l3_wan_dhcp_stop() {
    local pid n=0
    if pid=$(gf_l3_wan_dhcp_pid 2>/dev/null); then
        kill "$pid" 2>/dev/null || :
        while [ -d "/proc/$pid" ] && [ "$n" -lt 5 ]; do
            n=$((n + 1)); sleep 1
        done
        [ ! -d "/proc/$pid" ] || kill -9 "$pid" 2>/dev/null || :
    fi
    rm -f "$GF_RUN/udhcpc.pid"
}
# Strict WAN lease validation against the configured upstream network.
gf_upstream_address_valid() {
    LC_ALL=C awk -v ip="$1" -v network="$GF_WAN_NET" -v gateway="$GF_UPSTREAM" -v fallback="$GF_WAN_IP" '
        function ipv4(s,a,i){if(split(s,a,".")!=4)return 0;for(i=1;i<=4;i++)if(a[i]!~/^(0|[1-9][0-9]?[0-9]?)$/||a[i]+0>255)return 0;return 1}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        BEGIN{split(network,n,"/");lo=num(n[1]);hi=lo+2^(32-n[2])-1;
            exit !(ipv4(ip)&&num(ip)>lo&&num(ip)<hi&&ip!=gateway&&ip!=fallback)}' </dev/null
}
gf_l3_profile_print() {
    local wip="$GF_WAN_IP" wpre="$GF_WAN_PREFIX" wgw="$GF_UPSTREAM"
    if [ "$GF_WAN_MODE" = dhcp ]; then
        wip=dhcp wpre=dhcp wgw=dhcp
    fi
    printf '%s\n' "wan_ip=$wip" "wan_prefix=$wpre" "upstream_gateway=$wgw" \
        "primary_wan_observed=$GF_PRIMARY_WAN_OBSERVED" "primary_dhcp_start=$GF_PRIMARY_POOL_START" \
        "primary_dhcp_end=$GF_PRIMARY_POOL_END" "dhcp_start=$GF_POOL_START" "dhcp_end=$GF_POOL_END" \
        "dns1=$GF_DNS1" "dns2=$GF_DNS2" "legacy_dns_alias=${GF_LEGACY_DNS:-none}"
}
gf_network_context() (
    local digest
    digest=$(gf_l3_profile_print | sha256sum) || return 1
    digest=${digest%% *}
    case "$digest" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#digest}" -eq 64 ] || return 1
    printf '%s\n' "$digest"
)

gf_has_addr() {
    local output
    output=$(gf_ip -4 addr show dev "$1") || return 1
    printf '%s\n' "$output" | awk -v addr="$2" '$1=="inet" && $2==addr {found=1} END{exit !found}'
}
gf_no_addr() {
    local output
    output=$(gf_ip -4 addr show dev "$1") || return 1
    printf '%s\n' "$output" | awk -v addr="$2" '$1=="inet" && $2==addr {found=1} END{exit found}'
}
gf_chain_present() { gf_ipt -t "$1" -S "$2" >/dev/null 2>&1; }
gf_chain_absent() {
    local table="$1" chain="$2" listing
    listing=$(gf_ipt -t "$table" -S) || return 1
    printf '%s\n' "$listing" | awk -v c="$chain" '
        $1=="-N" && $2==c {found=1}
        $1=="-A" {for(i=3;i<NF;i++) if(($i=="-j" || $i=="-g") && $(i+1)==c)found=1}
        END {exit found}'
}
gf_hook_present() { gf_ipt -t "$1" -C "$2" -j "$3" >/dev/null 2>&1; }
gf_chain_create() {
    # Refuse an unexpected existing chain. Never flush unrelated rules.
    gf_chain_absent "$1" "$2" || return 1
    gf_ipt -t "$1" -N "$2"
}
gf_l3_prepare_firewall() {
    # All mutating work follows fencing and durable intent. Forwarding is
    # still disabled. Chain creation is intentionally not blindly replayable.
    local input_pos=1 forward_pos=1 rules
    [ "$(gf_forwarding_get)" = 0 ] || return 1
    if [ -n "${GF_CONTROL_IF:-}" ]; then
        gf_control_firewall_verify || return 1
        input_pos=2; forward_pos=3
    fi
    rules=$(gf_rules_read) && gf_policy_precedence "$rules" || return 1
    gf_chain_create filter AX53GF_IN &&
    gf_chain_create filter AX53GF_FWD &&
    gf_chain_create nat AX53GF_NAT &&
    gf_ipt -A AX53GF_IN -i "$GF_WAN" -m state --state ESTABLISHED,RELATED -j ACCEPT &&
    gf_ipt -A AX53GF_IN -i "$GF_WAN" -j DROP &&
    gf_ipt -A AX53GF_IN -i "$GF_LAN" -d "$GF_GW" -p udp --dport 53 -j ACCEPT &&
    gf_ipt -A AX53GF_IN -i "$GF_LAN" -d "$GF_GW" -p tcp --dport 53 -j ACCEPT &&
    gf_legacy_firewall &&
    gf_ipt -A AX53GF_IN -i "$GF_LAN" -p udp --dport 67 -j ACCEPT &&
    gf_ipt -A AX53GF_IN -j RETURN &&
    gf_ipt -A AX53GF_FWD -i "$GF_LAN" -o "$GF_WAN" -s "$GF_NET" -j ACCEPT &&
    gf_ipt -A AX53GF_FWD -i "$GF_WAN" -o "$GF_LAN" -d "$GF_NET" -m state --state ESTABLISHED,RELATED -j ACCEPT &&
    gf_ipt -A AX53GF_FWD -j DROP &&
    gf_ipt -t nat -A AX53GF_NAT -s "$GF_NET" -o "$GF_WAN" -j MASQUERADE &&
    gf_ipt -I INPUT "$input_pos" -j AX53GF_IN &&
    gf_ipt -I FORWARD "$forward_pos" -j AX53GF_FWD &&
    gf_ipt -t nat -I POSTROUTING 1 -j AX53GF_NAT
}
gf_legacy_off() {
    [ -z "$GF_LEGACY_DNS" ] || gf_no_addr "$GF_LAN" "$GF_LEGACY_DNS/32"
}
gf_legacy_claim() {
    [ -z "$GF_LEGACY_DNS" ] && return 0
    command -v arping >/dev/null || return 1
    gf_no_addr "$GF_LAN" "$GF_LEGACY_DNS/32" &&
        gf_ip addr add "$GF_LEGACY_DNS/32" dev "$GF_LAN" &&
        gf_has_addr "$GF_LAN" "$GF_LEGACY_DNS/32"
}
gf_legacy_release() {
    [ -z "$GF_LEGACY_DNS" ] || gf_addr_remove "$GF_LAN" "$GF_LEGACY_DNS/32"
}
gf_legacy_verify() {
    [ -z "$GF_LEGACY_DNS" ] || gf_has_addr "$GF_LAN" "$GF_LEGACY_DNS/32"
}
# Refresh gateway MAC only after all fallback services are ready. Driver
# capability and actual client cache updates remain commissioning gates.
gf_gateway_announce() {
    command -v arping >/dev/null || return 1
    arping -U -I "$GF_LAN" -c 3 "$GF_GW" >/dev/null 2>&1
}
gf_legacy_announce() {
    [ -z "$GF_LEGACY_DNS" ] && return 0
    arping -U -I "$GF_LAN" -c 3 "$GF_LEGACY_DNS" >/dev/null 2>&1
}
gf_legacy_firewall() {
    [ -z "$GF_LEGACY_DNS" ] && return 0
    gf_ipt -A AX53GF_IN -i "$GF_LAN" -d "$GF_LEGACY_DNS" -p udp --dport 53 -j ACCEPT &&
        gf_ipt -A AX53GF_IN -i "$GF_LAN" -d "$GF_LEGACY_DNS" -p tcp --dport 53 -j ACCEPT
}
gf_l3_claim() {
    local n=0 lib="${GF_LIB_ROOT:-/usr/lib/gateway-failover}"
    gf_no_addr "$GF_LAN" "$GF_GW/24" || return 1
    gf_legacy_off || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        mkdir -p "$GF_RUN" || return 1
        gf_wan_lease_clear
        gf_l3_wan_dhcp_stop
        gf_ip link set "$GF_WAN" up || return 1
        /sbin/udhcpc -p "$GF_RUN/udhcpc.pid" -s "$lib/wan-dhcp.script" \
            -i "$GF_WAN" -t 10 -T 2 -A 5 -b >/dev/null 2>&1 || return 1
        while ! gf_wan_lease_load 2>/dev/null; do
            [ "$n" -lt 15 ] || { gf_l3_wan_dhcp_stop; return 1; }
            n=$((n + 1)); sleep 1
        done
        gf_ip addr add "$GF_GW/24" dev "$GF_LAN" &&
        gf_has_addr "$GF_LAN" "$GF_GW/24" && gf_has_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX" && gf_legacy_claim
    else
        gf_no_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX" || return 1
        gf_ip link set "$GF_WAN" up &&
        gf_ip addr add "$GF_WAN_IP/$GF_WAN_PREFIX" dev "$GF_WAN" &&
        gf_ip addr add "$GF_GW/24" dev "$GF_LAN" &&
        gf_has_addr "$GF_LAN" "$GF_GW/24" && gf_has_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX" && gf_legacy_claim
    fi
}
gf_l3_start_routing() {
    # A dedicated table gives forwarded clients and locally sourced DNS a
    # fallback route without replacing the existing management default route.
    local rules
    gf_l3_wan_active_load || return 1
    rules=$(gf_rules_read) || return 1
    gf_routing_off && gf_policy_precedence "$rules" || return 1
    gf_ip route add "$GF_NET" dev "$GF_LAN" scope link table "$GF_TABLE" &&
    gf_ip route add "$GF_WAN_NET" dev "$GF_WAN" scope link table "$GF_TABLE" &&
    gf_ip route add default via "$GF_UPSTREAM" dev "$GF_WAN" table "$GF_TABLE" &&
    gf_ip rule add priority "$GF_RULE" from "$GF_NET" lookup "$GF_TABLE" &&
    gf_ip rule add priority "$((GF_RULE+1))" from "$GF_WAN_IP/32" lookup "$GF_TABLE" &&
    gf_forwarding_set 1
}
gf_l3_dns_pid() {
    local pid recorded identity
    [ -r "$GF_RUN/dnsmasq.pid" ] && [ -r "$GF_RUN/dnsmasq.identity" ] || return 1
    pid=$(cat "$GF_RUN/dnsmasq.pid") || return 1
    recorded=$(cat "$GF_RUN/dnsmasq.identity") || return 1
    identity=$(gf_identity "$pid") || return 1
    [ "$identity" = "$recorded" ] || return 1
    [ -r "/proc/$pid/cmdline" ] &&
        tr '\000' '\n' < "/proc/$pid/cmdline" | awk -v needle="$GF_RUN/dnsmasq.conf" '$0==needle {found=1} END{exit !found}' || return 1
    identity=$(gf_identity "$pid") || return 1
    [ "$identity" = "$recorded" ] || return 1
    printf '%s\n' "$pid"
}
gf_l3_dns_running() { gf_l3_dns_pid >/dev/null; }
gf_l3_dns_record() {
    local pid identity
    pid=$(cat "$GF_RUN/dnsmasq.pid") || return 1
    identity=$(gf_identity "$pid") || return 1
    [ -r "/proc/$pid/cmdline" ] &&
        tr '\000' '\n' < "/proc/$pid/cmdline" | awk -v needle="$GF_RUN/dnsmasq.conf" '$0==needle {found=1} END{exit !found}' || return 1
    printf '%s\n' "$identity" > "$GF_RUN/dnsmasq.identity"
}
gf_dns_config() {
    local bind_wan=""
    [ "$GF_WAN_MODE" = dhcp ] || bind_wan="@$GF_WAN_IP"
    cat <<EOF
interface=$GF_LAN
listen-address=$GF_GW${GF_LEGACY_DNS:+,$GF_LEGACY_DNS}
bind-interfaces
no-resolv
no-hosts
domain-needed
bogus-priv
server=$GF_DNS1$bind_wan
server=$GF_DNS2$bind_wan
dhcp-range=$GF_POOL_START,$GF_POOL_END,255.255.255.0,5m
dhcp-option=3,$GF_GW
dhcp-option=6,$GF_GW
dhcp-leasefile=$GF_RUN/dhcp.leases
pid-file=$GF_RUN/dnsmasq.pid
EOF
}
gf_dns_config_matches() {
    local expected actual
    expected=$(gf_dns_config) || return 1
    actual=$(cat "$GF_RUN/dnsmasq.conf") || return 1
    [ "$expected" = "$actual" ]
}
gf_l3_start_dns() {
    [ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ] || return 1
    mkdir -p "$GF_RUN" || return 1
    umask 077
    gf_dns_config > "$GF_RUN/dnsmasq.conf" || return 1
    /usr/sbin/dnsmasq --test -C "$GF_RUN/dnsmasq.conf" &&
        /usr/sbin/dnsmasq -C "$GF_RUN/dnsmasq.conf" &&
        gf_l3_dns_record && gf_l3_dns_running && gf_gateway_announce && gf_legacy_announce
}
gf_l3_stop_dns() {
    local pid recorded current n=0
    if [ -e "$GF_RUN/dnsmasq.pid" ] || [ -e "$GF_RUN/dnsmasq.identity" ]; then
        # Both files are required if a live process might exist. An interrupted
        # spawn with no recorded identity needs independent operator inspection.
        [ -r "$GF_RUN/dnsmasq.identity" ] || return 1
        recorded=$(cat "$GF_RUN/dnsmasq.identity") || return 1
        set -- $recorded
        [ "$#" -eq 2 ] || return 1
        pid=$1
        case "$pid" in ''|*[!0-9]*) return 1;; esac
        [ "$pid" -gt 1 ] || return 1
        case "$2" in ''|*[!0-9]*) return 1;; esac
        if [ -d "/proc/$pid" ]; then
            current=$(gf_identity "$pid") || return 1
            if [ "$current" = "$recorded" ]; then
                [ "$(gf_l3_dns_pid)" = "$pid" ] || return 1
                kill "$pid" || return 1
                while [ "$(gf_identity "$pid" 2>/dev/null || :)" = "$recorded" ]; do
                    [ "$n" -lt 5 ] || return 1
                    n=$((n+1)); sleep 1
                done
                # If readback failed while the same process might still live,
                # retain evidence and require the independent service gate.
                if [ -d "/proc/$pid" ]; then
                    current=$(gf_identity "$pid") || return 1
                    [ "$current" != "$recorded" ] || return 1
                fi
            fi
        fi
        rm -f "$GF_RUN/dnsmasq.pid" "$GF_RUN/dnsmasq.identity" || return 1
    fi
}
gf_l3_stop_routing() {
    # This is called only after qualified ownership and verified fencing.
    # Idempotent deletion of exact resources; unrelated rules are untouched.
    gf_forwarding_set 0 || return 1
    gf_rule_remove "$GF_RULE" "$GF_NET" || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        gf_wan_lease_load 2>/dev/null || :
    fi
    if [ -n "$GF_WAN_IP" ]; then
        gf_rule_remove "$((GF_RULE+1))" "$GF_WAN_IP/32" || return 1
    fi
    if [ -n "$GF_UPSTREAM" ]; then
        gf_route_remove default via "$GF_UPSTREAM" dev "$GF_WAN" || return 1
    fi
    if [ -n "$GF_WAN_NET" ]; then
        gf_route_remove "$GF_WAN_NET" dev "$GF_WAN" scope link || return 1
    fi
    gf_route_remove "$GF_NET" dev "$GF_LAN" scope link &&
    gf_routing_off
}
gf_remove_chain() {
    local table="$1" parent="$2" chain="$3" listing refs declared
    listing=$(gf_ipt -t "$table" -S) || return 1
    # Reject extra jumps/gotos rather than deleting other owners' references.
    refs=$(printf '%s\n' "$listing" | awk -v c="$chain" '
        $1=="-A" {for(i=3;i<NF;i++) if(($i=="-j" || $i=="-g") && $(i+1)==c) print}')
    declared=$(printf '%s\n' "$listing" | awk -v c="$chain" '$1=="-N" && $2==c {print}')
    if [ -z "$declared" ]; then
        [ -z "$refs" ] || return 1
        return 0
    fi
    [ "$declared" = "-N $chain" ] || return 1
    if [ -n "$refs" ]; then
        [ "$refs" = "-A $parent -j $chain" ] || return 1
        gf_ipt -t "$table" -D "$parent" -j "$chain" || return 1
    fi
    gf_ipt -t "$table" -F "$chain" &&
    gf_ipt -t "$table" -X "$chain" || return 1
    listing=$(gf_ipt -t "$table" -S) || return 1
    printf '%s\n' "$listing" | awk -v needle="-N $chain" '$0==needle {found=1} END{exit found ? 1 : 0}'
}
gf_l3_routing_dns_off() {
    [ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ] &&
        [ "$(gf_forwarding_get)" = 0 ] && gf_routing_off
}
gf_l3_release() {
    [ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ] || return 1
    [ "$(gf_forwarding_get)" = 0 ] || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        gf_l3_wan_dhcp_stop
        gf_wan_lease_load 2>/dev/null || :
    fi
    gf_legacy_release && gf_addr_remove "$GF_LAN" "$GF_GW/24" &&
    { [ -z "$GF_WAN_IP" ] || gf_addr_remove "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX"; } &&
    gf_wan_lease_clear &&
    gf_remove_chain nat POSTROUTING AX53GF_NAT &&
    gf_remove_chain filter FORWARD AX53GF_FWD &&
    gf_remove_chain filter INPUT AX53GF_IN
}
gf_l3_recover() {
    gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release && gf_l3_off
}
gf_hook_first() {
    local table="$1" parent="$2" chain="$3" listing first
    listing=$(gf_ipt -t "$table" -S "$parent") || return 1
    first=$(printf '%s\n' "$listing" | awk '$1=="-A" {print;exit}')
    [ "$first" = "-A $parent -j $chain" ]
}
gf_firewall_verify() {
    local table listing
    if [ -n "${GF_CONTROL_IF:-}" ]; then gf_control_firewall_verify || return 1; fi
    for table in filter nat; do
        listing=$(gf_ipt -t "$table" -S) || return 1
        printf '%s\n' "$listing" | awk -v table="$table" -v lan="$GF_LAN" -v wan="$GF_WAN" -v gw="$GF_GW" -v net="$GF_NET" -v alias="$GF_LEGACY_DNS" -v ctrl="${GF_CONTROL_IF:-}" '
            function expected(c,s){want[c,++total[c]]=s}
            BEGIN {
                if(table=="filter"){
                    expected("AX53GF_IN","-i " wan " -m state --state ESTABLISHED,RELATED -j ACCEPT")
                    expected("AX53GF_IN","-i " wan " -j DROP")
                    expected("AX53GF_IN","-d " gw "/32 -i " lan " -p udp -m udp --dport 53 -j ACCEPT")
                    expected("AX53GF_IN","-d " gw "/32 -i " lan " -p tcp -m tcp --dport 53 -j ACCEPT")
                    if(alias!=""){
                        expected("AX53GF_IN","-d " alias "/32 -i " lan " -p udp -m udp --dport 53 -j ACCEPT")
                        expected("AX53GF_IN","-d " alias "/32 -i " lan " -p tcp -m tcp --dport 53 -j ACCEPT")
                    }
                    expected("AX53GF_IN","-i " lan " -p udp -m udp --dport 67 -j ACCEPT")
                    expected("AX53GF_IN","-j RETURN")
                    expected("AX53GF_FWD","-s " net " -i " lan " -o " wan " -j ACCEPT")
                    expected("AX53GF_FWD","-d " net " -i " wan " -o " lan " -m state --state ESTABLISHED,RELATED -j ACCEPT")
                    expected("AX53GF_FWD","-j DROP")
                    parent["AX53GF_IN"]="INPUT"; parent["AX53GF_FWD"]="FORWARD"
                    position["INPUT"]=(ctrl!=""?2:1)
                    position["FORWARD"]=(ctrl!=""?3:1)
                } else {
                    expected("AX53GF_NAT","-s " net " -o " wan " -j MASQUERADE")
                    parent["AX53GF_NAT"]="POSTROUTING"; position["POSTROUTING"]=1
                }
            }
            $1=="-N" && $2 in total {declared[$2]++;next}
            $1=="-A" {
                c=$2
                if(c in total){
                    line=$0;sub(/^-A [^ ]+ /,"",line)
                    gsub(/RELATED,ESTABLISHED/,"ESTABLISHED,RELATED",line)
                    # Canonical iptables -S order: address selectors precede interfaces.
                    if(line!=want[c,++count[c]])bad=1
                }
                for(i=3;i<NF;i++)if(($i=="-j"||$i=="-g") && $(i+1) in total){
                    target=$(i+1)
                    if($0!="-A " parent[target] " -j " target)bad=1
                    refs[target]++
                }
                if(c=="INPUT"||c=="FORWARD"||c=="POSTROUTING"){
                    if(++pos[c]==position[c])first[c]=$0
                }
            }
            END{
                for(c in total)if(declared[c]!=1||count[c]!=total[c]||refs[c]!=1||
                    first[parent[c]]!="-A " parent[c] " -j " c)bad=1
                exit bad
            }' || return 1
    done
}
# A conservative RPDB contract: do not override or delete vendor policy.
# Any non-local rule ahead of the fallback priorities requires review,
# even if an operator believes its selectors are disjoint.
gf_policy_precedence() {
    printf '%s\n' "$1" | awk -v first="$GF_RULE" -v second="$((GF_RULE+1))" -v table="$GF_TABLE" '
        NF==0 {next}
        $1!~/^[0-9]+:$/ {bad=1;next}
        {
            p=$1; sub(/:$/,"",p); p+=0
            if(p==0){if(NF!=5||$1!="0:"||$2!="from"||$3!="all"||$4!="lookup"||$5!="local"||++local_count!=1)bad=1;next}
            if(p<second && p!=first)bad=1
            if(p!=first && p!=second)for(i=2;i<NF;i++)
                if(($i=="lookup"||$i=="table")&&$(i+1)==table)bad=1
        }
        END{exit !(local_count==1&&!bad)}'
}
gf_routing_verify() {
    local rules routes
    gf_l3_wan_active_load || return 1
    rules=$(gf_rules_read) || return 1
    routes=$(gf_table_read) || return 1
    gf_policy_precedence "$rules" &&
    gf_rule_matches "$(gf_rule_at "$rules" "$GF_RULE")" "$GF_RULE" "$GF_NET" &&
    gf_rule_matches "$(gf_rule_at "$rules" "$((GF_RULE+1))")" "$((GF_RULE+1))" "$GF_WAN_IP/32" &&
    printf '%s\n' "$routes" | awk -v lan="$GF_LAN" -v wan="$GF_WAN" -v gw="$GF_UPSTREAM" -v net="$GF_NET" -v upstream_net="$GF_WAN_NET" '
        NF==0 {next}
        NF==5 && $1=="default" && $2=="via" && $3==gw && $4=="dev" && $5==wan {seen["default"]++;next}
        NF==5 && $1==upstream_net && $2=="dev" && $3==wan && $4=="scope" && $5=="link" {seen["wan"]++;next}
        NF==5 && $1==net && $2=="dev" && $3==lan && $4=="scope" && $5=="link" {seen["lan"]++;next}
        {bad=1}
        END{exit !(seen["default"]==1&&seen["wan"]==1&&seen["lan"]==1&&!bad)}'
}
gf_route_via_wan() {
    local target="$1" source="$2" incoming="$3" output
    if [ -n "$incoming" ]; then
        output=$(gf_ip -4 route get "$target" from "$source" iif "$incoming") || return 1
    else
        output=$(gf_ip -4 route get "$target" from "$source") || return 1
    fi
    printf '%s\n' "$output" | awk -v target="$target" -v dev="$GF_WAN" -v gateway="$GF_UPSTREAM" '
        NR==1 {
            if($1!=target)bad=1
            for(i=1;i<NF;i++){
                if($i=="dev"){nd++;if($(i+1)!=dev)bad=1}
                if($i=="via"){ng++;if($(i+1)!=gateway)bad=1}
            }
        }
        END {exit !(nd==1&&ng==1&&!bad)}'
}
gf_routing_paths_verify() {
    # Verify actual FIB lookup for the locally sourced gateway, WAN
    # address and a representative forwarded client. Unsupported kernel
    # lookup syntax is a failed qualification, never a presumed route.
    gf_route_via_wan 1.1.1.1 "$GF_GW" "" &&
    gf_route_via_wan 1.1.1.1 "$GF_WAN_IP" "" &&
    gf_route_via_wan 1.1.1.1 "$GF_POOL_START" "$GF_LAN"
}
gf_l3_verify() {
    gf_l3_wan_active_load || return 1
    gf_has_addr "$GF_LAN" "$GF_GW/24" &&
    gf_has_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX" && gf_legacy_verify &&
    [ "$(gf_forwarding_get)" = 1 ] &&
    gf_firewall_verify &&
    gf_routing_verify && gf_routing_paths_verify &&
    gf_dns_config_matches && gf_l3_dns_running
}
gf_l3_addresses_services_off() {
    gf_no_addr "$GF_LAN" "$GF_GW/24" &&
    { [ "$GF_WAN_MODE" = dhcp ] && [ ! -e "$GF_RUN/wan.lease" ] && [ ! -e "$GF_RUN/udhcpc.pid" ] ||
      { [ "$GF_WAN_MODE" != dhcp ] && gf_no_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX"; }; } &&
    gf_legacy_off &&
    [ "$(gf_forwarding_get)" = 0 ] &&
    [ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ] &&
    gf_routing_off
}
gf_l3_off() {
    gf_l3_addresses_services_off &&
    gf_ipt -S INPUT >/dev/null && gf_ipt -S FORWARD >/dev/null &&
    gf_ipt -t nat -S POSTROUTING >/dev/null &&
    gf_chain_absent filter AX53GF_IN &&
    gf_chain_absent filter AX53GF_FWD &&
    gf_chain_absent nat AX53GF_NAT
}

# DHCP lease safety gate after cold boot/power loss.
# AX53 has no battery-backed RTC (wall clock resets/jumps across power loss)
# and stock dnsmasq writes epoch-based leases without fsync on UBIFS.
# Persisting dhcp.leases cannot prove lease completeness or expiration across
# an arbitrary power cut, so duplicate-IP safety requires waiting at least
# 360 monotonic seconds (300s 5m fallback lease + 60s margin) of THIS boot
# before reissuing DHCP leases. Fail closed on unreadable/invalid uptime.
gf_fallback_dhcp_wait_ready() {
    local clock="${1:-${GF_CLOCK_FILE:-/proc/uptime}}" elapsed
    [ -r "$clock" ] || return 1
    elapsed=$(awk 'NR==1&&$1~/^[0-9]+([.][0-9]+)?$/{sub(/[.].*/,"",$1);print $1;ok=1}END{exit !ok}' "$clock") || return 1
    case "$elapsed" in ''|*[!0-9]*) return 1;; esac
    [ "$elapsed" -ge 360 ]
}
