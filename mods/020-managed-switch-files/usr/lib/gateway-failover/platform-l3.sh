# IPv4 contingency L3 & WAN DHCP lifecycle controller primitives.
# All mutating functions MUST run serialized under ax53-network.lock.
# Separates received DHCP lease events, effectively applied configuration,
# controller-owned kernel resources (identified directly from kernel tables
# 203, RPDB priorities 10303/10304, AX53GF_* chains, and eth1.4094), and
# pending reconciliation state.

GF_LAN=br-lan
GF_WAN=eth1.4094
GF_GW=172.24.0.1
GF_NET=172.24.0.0/24
GF_WAN_MODE=static
GF_WAN_IP=
GF_UPSTREAM=
GF_WAN_PREFIX=
GF_WAN_NET=
GF_WAN_LEASE_DNS=
GF_TABLE=203
GF_RULE=10303
GF_LEGACY_DNS=
GF_RUN="${GF_RUN_ROOT:-/var/run}/ax53-fallback"

gf_ip() { ip "$@"; }
gf_ipt() { iptables "$@"; }
gf_dnsmasq() { /usr/sbin/dnsmasq "$@"; }
gf_l3_sleep_ms() {
    if command -v gf_sleep_ms >/dev/null 2>&1; then
        gf_sleep_ms "$1"
        return $?
    fi
    local ms="${1:-100}" sec
    case "$ms" in ''|*[!0-9]*) ms=100;; esac
    if [ "$ms" -le 0 ]; then return 0; fi
    if command -v usleep >/dev/null 2>&1; then
        usleep $((ms * 1000)) 2>/dev/null && return 0
    fi
    case "$(command -v sleep 2>/dev/null || :)" in
        /*)
            sec=$(LC_ALL=C awk -v ms="$ms" 'BEGIN{printf "%.3f\n", ms/1000}' </dev/null 2>/dev/null || echo 1)
            sleep "$sec" 2>/dev/null && return 0;;
    esac
    sleep 1
}
gf_l3_poll_now() {
    if command -v gf_poll_now >/dev/null 2>&1; then
        gf_poll_now
        return $?
    fi
    LC_ALL=C awk 'NR==1 && $1~/^[0-9]+([.][0-9]+)?$/ {print $1; ok=1; exit} END{if(!ok) exit 1}' "${GF_CLOCK_FILE:-/proc/uptime}" 2>/dev/null
}
gf_l3_poll_expired() {
    if command -v gf_poll_expired >/dev/null 2>&1; then
        gf_poll_expired "$1" "$2"
        return $?
    fi
    local start="${1:-}" budget_ms="${2:-0}" now
    [ -n "$start" ] || return 1
    now=$(gf_l3_poll_now 2>/dev/null) || return 1
    LC_ALL=C awk -v t0="$start" -v t1="$now" -v limit="$budget_ms" 'BEGIN {
        if (t0 !~ /^[0-9]+([.][0-9]+)?$/ || t1 !~ /^[0-9]+([.][0-9]+)?$/ || limit !~ /^[0-9]+$/) exit 1
        if (t1 + 0 < t0 + 0) exit 0
        exit (int(((t1 - t0) * 1000) + 0.5) >= (limit + 0) ? 0 : 1)
    }' </dev/null 2>/dev/null
}
gf_forwarding_get() { cat /proc/sys/net/ipv4/ip_forward; }
gf_forwarding_set() {
    case "$1" in 0|1) ;; *) return 1;; esac
    printf '%s\n' "$1" > /proc/sys/net/ipv4/ip_forward
}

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

# Remove an owned RPDB rule at exact priority looking up GF_TABLE, even if
# wan.applied was lost! Refuses any foreign rule that does not lookup GF_TABLE.
gf_rule_remove_owned() {
    local priority="$1" expected_src="${2:-}" rules entry actual_src
    rules=$(gf_rules_read) || return 1
    gf_routing_refs_owned "$rules" || return 1
    case "$priority" in "$GF_RULE"|"$((GF_RULE+1))") ;; *) return 1;; esac
    entry=$(gf_rule_at "$rules" "$priority") || return 1
    [ -n "$entry" ] || return 0
    [ "$(printf '%s\n' "$entry" | wc -l)" -eq 1 ] || return 1
    actual_src=$(printf '%s\n' "$entry" | awk -v p="$priority:" -v table="$GF_TABLE" '
        NF==5 && $1==p && $2=="from" && $4=="lookup" && $5==table {print $3; ok=1}
        END {exit !ok}') || return 1
    if [ -n "$expected_src" ]; then
        gf_rule_matches "$entry" "$priority" "$expected_src" || return 1
        gf_ip -4 rule del priority "$priority" from "$expected_src" lookup "$GF_TABLE" || return 1
    else
        gf_ip -4 rule del priority "$priority" from "$actual_src" lookup "$GF_TABLE" || return 1
    fi
    rules=$(gf_rules_read) || return 1
    [ -z "$(gf_rule_at "$rules" "$priority")" ]
}

gf_rule_remove() {
    gf_rule_remove_owned "$1" "$2"
}

# Interpret only the shapes owned by the fallback route plan. In recovery
# the applied lease can be absent, so addresses are checked structurally
# rather than inferred from the receipt. Preserve the native row for exact
# deletion and reject duplicates, aliases and unknown attributes.
gf_routing_table_inventory() {
    local listing="$1" mode="${2:-partial}"
    printf '%s\n' "$listing" | LC_ALL=C awk \
        -v wan="$GF_WAN" -v lan="$GF_LAN" -v net="$GF_NET" \
        -v upstream="${GF_WAN_NET:-}" -v gateway="${GF_UPSTREAM:-}" -v mode="$mode" '
        function ipv4(s, a,i){
            if(split(s,a,".")!=4)return 0
            for(i=1;i<=4;i++)if(a[i]!~/^(0|[1-9][0-9]?[0-9]?)$/||a[i]+0>255)return 0
            return 1
        }
        function cidr(s, a,p){
            if(split(s,a,"/")!=2||!ipv4(a[1])||a[2]!~/^[1-9][0-9]?$/)return 0
            p=a[2]+0
            return p>=8&&p<=30
        }
        NF==0 {next}
        {
            kind=""
            if(NF==5&&$1=="default"&&$2=="via"&&ipv4($3)&&$4=="dev"&&$5==wan){
                kind="default"
                if(mode=="full"&&$3!=gateway)bad=1
            } else if(NF==5&&cidr($1)&&$2=="dev"&&$3==wan&&$4=="scope"&&$5=="link"){
                kind="wan"
                if(mode=="full"&&$1!=upstream)bad=1
            } else if(NF==5&&$1==net&&$2=="dev"&&$3==lan&&$4=="scope"&&$5=="link"){
                kind="lan"
            } else {bad=1;next}
            if(seen[kind]++)bad=1
            records[kind]=$0
        }
        END{
            if(mode=="full"&&(!seen["default"]||!seen["wan"]||!seen["lan"]))bad=1
            else if(mode=="empty"&&(seen["default"]||seen["wan"]||seen["lan"]))bad=1
            else if(mode=="lan"&&(!seen["lan"]||seen["wan"]||seen["default"]))bad=1
            else if(mode!="partial"&&mode!="empty"&&mode!="lan"&&mode!="full")bad=1
            if(bad)exit 1
            if(seen["default"])print records["default"]
            if(seen["wan"])print records["wan"]
            if(seen["lan"])print records["lan"]
        }'
}

# Confirm that no other policy rule references our private table. Unlike
# forwarding admission, recovery does not require a complete RPDB baseline.
gf_routing_refs_owned() {
    local rules="$1"
    printf '%s\n' "$rules" | LC_ALL=C awk -v first="$GF_RULE" -v second="$((GF_RULE+1))" -v table="$GF_TABLE" -v lan="$GF_NET" '
        function host(s,a,i){
            sub(/\/32$/,"",s)
            if(split(s,a,".")!=4)return 0
            for(i=1;i<=4;i++)if(a[i]!~/^(0|[1-9][0-9]?[0-9]?)$/||a[i]+0>255)return 0
            return 1
        }
        NF==0 {next}
        $1!~/^[0-9]+:$/ {bad=1;next}
        {
            p=$1;sub(/:$/,"",p);p+=0
            if(p==first||p==second){
                if(NF!=5||$2!="from"||$4!="lookup"||$5!=table||seen[p]++)bad=1
                if(p==first&&$3!=lan)bad=1
                if(p==second&&!host($3))bad=1
            } else for(i=2;i<NF;i++)
                if(($i=="lookup"||$i=="table")&&$(i+1)==table)bad=1
        }
        END{exit bad}'
}

gf_routing_off() {
    local table rules
    table=$(gf_table_read) || return 1
    rules=$(gf_rules_read) || return 1
    gf_routing_table_inventory "$table" empty >/dev/null &&
        gf_routing_refs_owned "$rules" &&
        [ -z "$(gf_rule_at "$rules" "$GF_RULE")" ] &&
        [ -z "$(gf_rule_at "$rules" "$((GF_RULE+1))")" ]
}

gf_route_remove() {
    local dest="$1" output entry expected
    shift
    output=$(gf_table_read) || return 1
    entry=$(printf '%s\n' "$output" | awk -v d="$dest" '$1==d {print}')
    [ -n "$entry" ] || return 0
    # The native deletion must match the complete observed route. Merely
    # matching a destination is insufficient to establish ownership.
    expected="$dest $*"
    [ "$entry" = "$expected" ] || return 1
    gf_ip -4 route del "$dest" "$@" table "$GF_TABLE" || return 1
    output=$(gf_table_read) || return 1
    [ -z "$(printf '%s\n' "$output" | awk -v d="$dest" '$1==d {print}')" ]
}

# Do not flush or infer ownership from a table number. Reconcile only the
# validated native rows, and confirm absence by a fresh kernel read.
gf_table_clear_owned() {
    local output snapshot rules line
    rules=$(gf_rules_read) || return 1
    gf_routing_refs_owned "$rules" || return 1
    output=$(gf_table_read) || return 1
    snapshot=$(gf_routing_table_inventory "$output" partial) || return 1
    [ -n "$snapshot" ] || return 0
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        set -- $line
        if [ "$1" = default ]; then
            gf_ip -4 route del default via "$3" dev "$5" table "$GF_TABLE" || return 1
        else
            gf_ip -4 route del "$1" dev "$3" scope link table "$GF_TABLE" || return 1
        fi
    done <<EOF
$snapshot
EOF
    output=$(gf_table_read) || return 1
    gf_routing_table_inventory "$output" empty >/dev/null
}

gf_addr_remove() {
    if gf_has_addr "$1" "$2"; then
        gf_ip addr del "$2" dev "$1" || return 1
    fi
    gf_no_addr "$1" "$2"
}

# Remove all IPv4 addresses on GF_WAN (in dynamic DHCP mode or explicit cleanup)
# by inspecting kernel state directly, never depending on wan.applied existing.
gf_wan_addrs_clear_owned() {
    local addrs cidr
    addrs=$(gf_ip -4 addr show dev "$GF_WAN") || return 1
    for cidr in $(printf '%s\n' "$addrs" | awk '$1=="inet"{print $2}'); do
        gf_addr_remove "$GF_WAN" "$cidr" || return 1
    done
    addrs=$(gf_ip -4 addr show dev "$GF_WAN") || return 1
    printf '%s\n' "$addrs" | awk '$1=="inet"{bad=1} END{exit bad}'
}

gf_mask_to_prefix() {
    LC_ALL=C awk -v m="$1" '
        BEGIN {
            if (m ~ /^[1-9][0-9]?$/ && m+0 >= 8 && m+0 <= 30) { print m+0; exit 0 }
            if (split(m, a, ".") != 4) exit 1
            bits = 0; zero = 0
            for (i = 1; i <= 4; i++) {
                if (a[i] !~ /^(0|[1-9][0-9]?[0-9]?)$/ || a[i] + 0 > 255) exit 1
                v = a[i] + 0
                for (b = 7; b >= 0; b--) {
                    bit = int(v / (2 ^ b)) % 2
                    if (bit == 1) {
                        if (zero) exit 1
                        bits++
                    } else {
                        zero = 1
                    }
                }
            }
            if (bits < 8 || bits > 30) exit 1
            print bits
        }' </dev/null
}

gf_l3_load() {
    local f="$1" row bytes network
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    bytes=$(wc -c < "$f") || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 4096 ] || return 1
    row=$(LC_ALL=C awk -F= -v control="${GF_CONTROL_IP:-}" '
        function oct(s) {return s ~ /^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,n,i) {n=split(s,a,".");if(n!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a) {split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        function within(n,lo,hi) {return n>=lo && n<=hi}
        function overlap(a,b,c,d) {return a<=d && c<=b}
        function host(s,p,a) {split(s,a,".");return ipv4(s) && index(s,p)==1 && a[4]>0 && a[4]<255}
        function usable_unicast(s,a) {
            if(!ipv4(s))return 0
            split(s,a,".")
            return !(a[1]==0||a[1]==127||a[1]>=224||(a[1]==169&&a[2]==254))
        }
        function safe_dns(s,a) {
            if(!usable_unicast(s))return 0
            split(s,a,".")
            return !(a[1]==172&&a[2]>=24&&a[2]<=31)
        }
        /^#/ || /^$/ {next}
        NF!=2 || $1 !~ /^(wan_ip|wan_prefix|upstream_gateway|primary_wan_observed|primary_dhcp_start|primary_dhcp_end|dhcp_start|dhcp_end|dns1|dns2|legacy_dns_alias)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2}
        END {
            if(bad)exit 1
            if(v["primary_wan_observed"]=="") v["primary_wan_observed"]="none"
            if(v["legacy_dns_alias"]=="") v["legacy_dns_alias"]="none"
            if(v["legacy_dns_alias"]!="none" && v["legacy_dns_alias"]!="172.24.0.53") exit 1
            if(v["primary_wan_observed"]!="none" && !ipv4(v["primary_wan_observed"])) exit 1
            if(!host(v["primary_dhcp_start"],"172.24.0.") || !host(v["primary_dhcp_end"],"172.24.0.") ||
               !host(v["dhcp_start"],"172.24.0.") || !host(v["dhcp_end"],"172.24.0.") ||
               !safe_dns(v["dns1"]) || !safe_dns(v["dns2"]) || v["dns1"]==v["dns2"]) exit 1
            a=num(v["dhcp_start"]);b=num(v["dhcp_end"]);ps=num(v["primary_dhcp_start"]);pe=num(v["primary_dhcp_end"])
            if(a>b||ps>pe||overlap(a,b,ps,pe)||a<num("172.24.0.3")||
                within(num("172.24.0.53"),a,b)||within(num("172.24.0.113"),a,b)||within(num("172.24.0.200"),a,b)) exit 1
            if(control!=""){
                if(!ipv4(control)) exit 1
                c=int(num(control)/4)*4
                if(within(num(v["dns1"]),c,c+3)||within(num(v["dns2"]),c,c+3)) exit 1
            }
            dhcp_mode=(v["wan_ip"]=="dhcp" && v["wan_prefix"]=="dhcp" && v["upstream_gateway"]=="dhcp")
            if(dhcp_mode){
                print "dhcp","dhcp","dhcp","dhcp",v["primary_wan_observed"],v["primary_dhcp_start"],v["primary_dhcp_end"],v["dhcp_start"],v["dhcp_end"],v["dns1"],v["dns2"],v["legacy_dns_alias"]
                exit 0
            }
            # Validate the shared WAN subnet contract after parsing.
            # Keep the static-only collision and DNS constraints here.
            if(!ipv4(v["wan_ip"]) || !ipv4(v["upstream_gateway"]) ||
                v["wan_prefix"]!~/^[1-9][0-9]?$/) exit 1
            w=num(v["wan_ip"]);g=num(v["upstream_gateway"])
            if(v["primary_wan_observed"]!="none"){
                p=num(v["primary_wan_observed"])
                if(p==w||p==g) exit 1
            }
            if(v["dns1"]==v["wan_ip"] || v["dns2"]==v["wan_ip"]) exit 1
            print v["wan_ip"],v["wan_prefix"],"static",v["upstream_gateway"],v["primary_wan_observed"],v["primary_dhcp_start"],v["primary_dhcp_end"],v["dhcp_start"],v["dhcp_end"],v["dns1"],v["dns2"],v["legacy_dns_alias"]
        }' "$f") || return 1
    set -- $row
    [ "$#" -eq 12 ] || return 1
    if [ "$1" = dhcp ]; then
        GF_WAN_MODE=dhcp
        GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    else
        network=$(gf_wan_lease_validate "$1" "$2" "$4") || return 1
        GF_WAN_MODE=static
        GF_WAN_IP=$1 GF_WAN_PREFIX=$2 GF_WAN_NET=$network GF_UPSTREAM=$4
    fi
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    GF_PRIMARY_WAN_OBSERVED=$5 GF_PRIMARY_POOL_START=$6 GF_PRIMARY_POOL_END=$7
    GF_POOL_START=$8 GF_POOL_END=$9 GF_DNS1=${10} GF_DNS2=${11} GF_LEGACY_DNS=${12}
    [ "$GF_LEGACY_DNS" != none ] || GF_LEGACY_DNS=
}

# Validate any dynamic IPv4 DHCP lease (public, CGNAT, or RFC1918) against
# local non-overlap invariants (LAN 172.24/13, recovery 192.168.10/24, control /30).
gf_wan_lease_validate() {
    LC_ALL=C awk -v ip="$1" -v prefix="$2" -v gw="$3" -v control="${GF_CONTROL_IP:-}" '
        function oct(s){return s ~ /^(0|[1-9][0-9]?[0-9]?)$/ && s+0<=255}
        function ipv4(s,a,i){if(split(s,a,".")!=4)return 0;for(i=1;i<=4;i++)if(!oct(a[i]))return 0;return 1}
        function num(s,a){split(s,a,".");return ((a[1]*256+a[2])*256+a[3])*256+a[4]}
        function dotted(n){return sprintf("%d.%d.%d.%d",int(n/16777216),int(n/65536)%256,int(n/256)%256,n%256)}
        function overlap(a,b,c,d){return a<=d && c<=b}
        BEGIN {
            if(!ipv4(ip) || !ipv4(gw) || prefix !~ /^[1-9][0-9]?$/ || prefix+0<8 || prefix+0>30) exit 1
            split(ip,a,"."); split(gw,ga,".")
            if(a[1]==0 || a[1]==127 || a[1]>=224 || (a[1]==169 && a[2]==254)) exit 1
            if(ga[1]==0 || ga[1]==127 || ga[1]>=224 || (ga[1]==169 && ga[2]==254)) exit 1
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

# Boot-local monotonic seconds. Never substitute wall time or zero on read failure.
gf_wan_now() {
    LC_ALL=C awk 'NR==1 && $1~/^[0-9]+([.][0-9]+)?$/ {sub(/[.].*/,"",$1); print $1; ok=1; exit} END {if(!ok) exit 1}' "${GF_CLOCK_FILE:-/proc/uptime}"
}
gf_wan_deadline_live() {
    local now
    now=$(gf_wan_now) || return 1
    LC_ALL=C awk -v now="$now" -v end="$1" 'BEGIN {exit !(end~/^[0-9]+$/ && end+0>now+0)}'
}
gf_wan_event_deadline() {
    local now
    now=$(gf_wan_now) || return 1
    # Use awk numeric arithmetic, not 32-bit shell arithmetic. Treat the
    # infinite DHCP sentinel as a conservative finite upper bound.
    LC_ALL=C awk -v now="$now" -v ts="$1" -v lease="$2" 'BEGIN {
        if(ts!~/^[0-9]+$/ || lease!~/^[0-9]+$/ || lease+0<1 ||
           lease+0>4294967295 || ts+0>now+0 || ts+0+lease+0<=now+0) exit 1
        printf "%.0f\n", ts+0+lease+0
    }'
}
# Publish canonical volatile records, never follow symlinks or reuse a
# predictable temporary filename. Callers serialize through the owner lock.
gf_wan_publish_record() (
    umask 077
    local target="$1" tmp
    shift
    case "$target" in
        "$GF_RUN/wan.received"|"$GF_RUN/wan.applied"|"$GF_RUN/wan.lease"|"$GF_RUN/wan.reconcile") ;;
        *) return 1;;
    esac
    [ ! -L "$GF_RUN" ] && mkdir -p "$GF_RUN" && [ -d "$GF_RUN" ] || return 1
    [ ! -L "$target" ] && { [ ! -e "$target" ] || [ -f "$target" ]; } || return 1
    tmp=$(mktemp "$target.tmp.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$@" > "$tmp" && chmod 0600 "$tmp" && mv "$tmp" "$target"
)

gf_wan_record_write() {
    local target="$1" ip="$2" prefix="$3" gw="$4" dns="${5:-}" deadline="${6:-}" net
    net=$(gf_wan_lease_validate "$ip" "$prefix" "$gw") || return 1
    [ "$GF_WAN_MODE" != dhcp ] || gf_wan_deadline_live "$deadline" || return 1
    # DNS here is observed DHCP metadata, not the resolver configuration.
    # Reject records that could introduce additional keys or lines.
    case "$dns" in *[!0-9.\ ]*) return 1;; esac
    case "$deadline" in *[!0-9]*) return 1;; esac
    [ "${#dns}" -le 64 ] || return 1
    gf_wan_publish_record "$target" "wan_ip=$ip" "wan_prefix=$prefix" "wan_net=$net" \
        "upstream_gateway=$gw" "dns=$dns" "expires_at=$deadline"
}

gf_wan_record_read() {
    local f="$1" record bytes ip pre declared_net gw dns deadline net
    # A failed/malformed read must never leave a previous lease in globals.
    GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    bytes=$(wc -c < "$f") || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 512 ] || return 1
    # Parse the complete immutable record once; never combine values from
    # different file generations. Exact schema and trailing newline required.
    # Legacy Build13 records have no expires_at line; they load with an empty
    # deadline and are still rejected in DHCP mode by gf_wan_deadline_live.
    record=$(LC_ALL=C awk -F= -v bytes="$bytes" '
        BEGIN {keys[1]="wan_ip";keys[2]="wan_prefix";keys[3]="wan_net";
               keys[4]="upstream_gateway";keys[5]="dns";keys[6]="expires_at";
               for(i=1;i<=6;i++) v[i]=""}
        {if(NF!=2 || $1!=keys[NR]) bad=1; v[NR]=$2; size+=length($0)+1}
        END {
            if(bad || (NR!=5 && NR!=6) || size!=bytes || v[1]=="" || v[2]=="" ||
               v[3]=="" || v[4]=="" || v[5]!~/^[0-9. ]*$/ ||
               length(v[5])>64 || v[6]!~/^[0-9]*$/) exit 1
            for(i=1;i<=6;i++) print keys[i] "=" v[i]
        }' "$f") || return 1
    {
        IFS= read -r ip && IFS= read -r pre && IFS= read -r declared_net &&
        IFS= read -r gw && IFS= read -r dns && IFS= read -r deadline
    } <<EOF || return 1
$record
EOF
    ip=${ip#wan_ip=} pre=${pre#wan_prefix=} declared_net=${declared_net#wan_net=}
    gw=${gw#upstream_gateway=} dns=${dns#dns=} deadline=${deadline#expires_at=}
    net=$(gf_wan_lease_validate "$ip" "$pre" "$gw") || return 1
    [ "$net" = "$declared_net" ] || return 1
    GF_WAN_IP="$ip" GF_WAN_PREFIX="$pre" GF_WAN_NET="$net" GF_UPSTREAM="$gw"
    GF_WAN_LEASE_DNS="$dns" GF_WAN_EXPIRES="$deadline"
}

# Separation of lease lifecycle states:
#   wan.received — latest valid lease received from DHCP server
#   wan.reconcile — pending reconciliation state during/after apply
#   wan.applied — configuration effectively applied and verified in kernel
#   wan.lease — legacy Build13 mirror, removed during cleanup; never authoritative
# The record is committed only after reading back the exact requested lease.
# Syntactically valid but unrelated values cannot acknowledge a renewal.
gf_wan_applied_matches() {
    local ip="$1" prefix="$2" gateway="$3" dns="$4" deadline="$5"
    gf_wan_record_read "$GF_RUN/wan.applied" &&
        [ "$GF_WAN_IP" = "$ip" ] &&
        [ "$GF_WAN_PREFIX" = "$prefix" ] &&
        [ "$GF_UPSTREAM" = "$gateway" ] &&
        [ "$GF_WAN_LEASE_DNS" = "$dns" ] &&
        [ "$GF_WAN_EXPIRES" = "$deadline" ] &&
        gf_wan_deadline_live "$GF_WAN_EXPIRES"
}

gf_wan_received_save() { gf_wan_record_write "$GF_RUN/wan.received" "$@"; }
gf_wan_received_load() {
    gf_wan_record_read "$GF_RUN/wan.received" || return 1
    [ "$GF_WAN_MODE" != dhcp ] && return 0
    if gf_wan_deadline_live "$GF_WAN_EXPIRES"; then return 0; fi
    GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    return 1
}
gf_wan_applied_save() {
    gf_wan_record_write "$GF_RUN/wan.applied" "$@" &&
        rm -f "$GF_RUN/wan.lease"
}
# Compare the received receipt to the already validated applied tuple.
# Run in a subshell so the metadata read cannot overwrite the caller's
# loaded lease. Legacy applied-only records remain readable.
gf_wan_received_matches_loaded() (
    local ip="$GF_WAN_IP" prefix="$GF_WAN_PREFIX" net="$GF_WAN_NET"
    local gateway="$GF_UPSTREAM" dns="$GF_WAN_LEASE_DNS" deadline="$GF_WAN_EXPIRES"
    if [ ! -e "$GF_RUN/wan.received" ] && [ ! -L "$GF_RUN/wan.received" ]; then return 0; fi
    gf_wan_record_read "$GF_RUN/wan.received" &&
        [ "$GF_WAN_IP" = "$ip" ] && [ "$GF_WAN_PREFIX" = "$prefix" ] &&
        [ "$GF_WAN_NET" = "$net" ] && [ "$GF_UPSTREAM" = "$gateway" ] &&
        [ "$GF_WAN_LEASE_DNS" = "$dns" ] && [ "$GF_WAN_EXPIRES" = "$deadline" ]
)

gf_wan_applied_load() {
    # A stale mirror must not become authority after a torn publication.
    GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    [ ! -e "$GF_RUN/wan.reconcile" ] && [ ! -L "$GF_RUN/wan.reconcile" ] || return 1
    gf_wan_record_read "$GF_RUN/wan.applied" || return 1
    [ "$GF_WAN_MODE" != dhcp ] && return 0
    if gf_wan_deadline_live "$GF_WAN_EXPIRES" &&
        gf_wan_received_matches_loaded; then
        return 0
    fi
    # Do not leak expired/legacy record values into callers that probe state
    # after a failed load.
    GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    return 1
}

# Backwards-compatible aliases used by existing callers/tests:
gf_wan_lease_save() { gf_wan_applied_save "$@"; }
gf_wan_lease_load() { gf_wan_applied_load; }
gf_wan_lease_clear() {
    rm -f "$GF_RUN/wan.applied" "$GF_RUN/wan.lease" "$GF_RUN/wan.received" "$GF_RUN/wan.reconcile" || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
        GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    fi
}

gf_wan_reconcile_mark() {
    gf_wan_publish_record "$GF_RUN/wan.reconcile" "$1"
}
gf_wan_reconcile_clear() { rm -f "$GF_RUN/wan.reconcile"; }

gf_l3_wan_active_load() {
    [ "$GF_WAN_MODE" != dhcp ] && return 0
    gf_wan_applied_load
}

# Strict identity of controller-owned udhcpc: PID + proc start time + cmdline.
# Return the verified identity itself instead of reopening a pid/identity
# record after validating it. Both public accessors use the same snapshot.
gf_l3_wan_dhcp_identity() {
    local pid recorded
    [ -f "$GF_RUN/udhcpc.pid" ] && [ ! -L "$GF_RUN/udhcpc.pid" ] || return 1
    [ -f "$GF_RUN/udhcpc.identity" ] && [ ! -L "$GF_RUN/udhcpc.identity" ] || return 1
    pid=$(cat "$GF_RUN/udhcpc.pid" 2>/dev/null) || return 1
    case "$pid" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#pid}" -le 10 ] && [ "$pid" -gt 1 ] && [ "$pid" -le 2147483647 ] || return 1
    recorded=$(gf_owner_record_read "$GF_RUN/udhcpc.identity" 2>/dev/null) || return 1
    [ "${recorded%% *}" = "$pid" ] &&
        gf_wan_client_matches "$pid" "$recorded" || return 1
    [ "$(cat "$GF_RUN/udhcpc.pid" 2>/dev/null)" = "$pid" ] &&
        [ "$(gf_owner_record_read "$GF_RUN/udhcpc.identity" 2>/dev/null)" = "$recorded" ] || return 1
    printf '%s\n' "$recorded"
}

gf_l3_wan_dhcp_pid() {
    local identity
    identity=$(gf_l3_wan_dhcp_identity) || return 1
    printf '%s\n' "${identity%% *}"
}

# A process that no longer exists, has been reaped/reused, or is a zombie
# cannot execute DHCP writes. Unreadable identity is not proof of exit.
gf_wan_client_exited() {
    local pid="$1" identity="$2" current line
    [ -d "/proc/$pid" ] || return 0
    current=$(gf_identity "$pid" 2>/dev/null) || return 1
    [ "$current" = "$identity" ] || return 0
    IFS= read -r line 2>/dev/null < "/proc/$pid/stat" || return 1
    line=${line##*) }
    case "$line" in Z\ *|X\ *|x\ *) return 0;; esac
    return 1
}

gf_wan_client_matches() {
    local pid="$1" identity="$2" current
    [ -n "$identity" ] || return 1
    current=$(gf_identity "$pid" 2>/dev/null) || return 1
    [ "$current" = "$identity" ] || return 1
    [ -r "/proc/$pid/cmdline" ] || return 1
    tr '\000' '\n' < "/proc/$pid/cmdline" 2>/dev/null | awk -v s="${GF_LIB_ROOT:-/usr/lib/gateway-failover}/wan-dhcp.script" -v wan="$GF_WAN" '
        NR==1 && ($0=="udhcpc" || $0=="/sbin/udhcpc") {u=1}
        previous=="-s" && $0==s {cb=1}
        previous=="-i" && $0==wan {iface=1}
        {previous=$0}
        END {exit !(u && cb && iface)}' || return 1
    [ "$(gf_identity "$pid" 2>/dev/null || :)" = "$identity" ]
}

gf_owned_process_stop() {
    local pid="$1" identity="$2" exited="$3" matches="$4" n=0 poll_t0=""
    "$exited" "$pid" "$identity" && return 0
    "$matches" "$pid" "$identity" || return 1
    kill "$pid" 2>/dev/null || { "$exited" "$pid" "$identity"; return $?; }
    poll_t0=$(gf_l3_poll_now 2>/dev/null || :)
    until "$exited" "$pid" "$identity"; do
        if [ "$n" -ge 100 ] || gf_l3_poll_expired "$poll_t0" 5000; then break; fi
        n=$((n+1)); gf_l3_sleep_ms 50
    done
    "$exited" "$pid" "$identity" && return 0
    "$matches" "$pid" "$identity" || return 1
    kill -9 "$pid" 2>/dev/null || { "$exited" "$pid" "$identity"; return $?; }
    n=0
    poll_t0=$(gf_l3_poll_now 2>/dev/null || :)
    until "$exited" "$pid" "$identity"; do
        [ "$n" -lt 100 ] && ! gf_l3_poll_expired "$poll_t0" 5000 || return 1
        n=$((n+1)); gf_l3_sleep_ms 50
    done
}

gf_wan_client_stop() {
    gf_owned_process_stop "$1" "$2" gf_wan_client_exited gf_wan_client_matches
}

gf_l3_wan_dhcp_stop() {
    local pid id f name found_other=0 recorded=""
    # A client can outlive its native pidfile, including interrupted startup.
    # Preserve malformed or ambiguous ownership instead of clearing the
    # queue on the assumption that a failed identity lookup proves exit.
    if [ -e "$GF_RUN/udhcpc.identity" ] || [ -L "$GF_RUN/udhcpc.identity" ]; then
        recorded=$(gf_owner_record_read "$GF_RUN/udhcpc.identity") || return 1
        pid="${recorded%% *}"
        gf_wan_client_stop "$pid" "$recorded" || return 1
    fi
    for f in /proc/[0-9]*/comm; do
        [ -r "$f" ] || continue
        IFS= read -r name 2>/dev/null < "$f" || continue
        [ "$name" = udhcpc ] || continue
        pid=${f#/proc/}; pid=${pid%/comm}
        id=$(gf_identity "$pid" 2>/dev/null) || continue
        if gf_wan_client_matches "$pid" "$id"; then
            found_other=1
            gf_wan_client_stop "$pid" "$id" || return 1
        fi
    done
    if [ "$found_other" -eq 1 ]; then
        for f in /proc/[0-9]*/comm; do
            [ -r "$f" ] || continue
            IFS= read -r name 2>/dev/null < "$f" || continue
            [ "$name" = udhcpc ] || continue
            pid=${f#/proc/}; pid=${pid%/comm}
            id=$(gf_identity "$pid" 2>/dev/null) || continue
            if gf_wan_client_matches "$pid" "$id"; then
                return 1
            fi
        done
    fi
    if [ -n "$recorded" ]; then
        [ "$(gf_owner_record_read "$GF_RUN/udhcpc.identity")" = "$recorded" ] &&
            gf_wan_client_exited "${recorded%% *}" "$recorded" || return 1
    else
        [ ! -e "$GF_RUN/udhcpc.identity" ] && [ ! -L "$GF_RUN/udhcpc.identity" ] || return 1
    fi
    rm -f "$GF_RUN/udhcpc.pid" "$GF_RUN/udhcpc.identity" &&
        gf_wan_queue_reset
}

# Single native flock contract for the publisher and queue reset.
# Callers own FD 8 until publication/reset completes. Never unlink the
# lock inode while a previous-generation callback might still hold it.
gf_wan_queue_lock() {
    local qdir="$1" lock="$1/.seq.lock"
    [ -d "$qdir" ] && [ ! -L "$qdir" ] || return 1
    [ ! -L "$lock" ] && { [ ! -e "$lock" ] || [ -f "$lock" ]; } || return 1
    : >> "$lock" || return 1
    exec 8<>"$lock" || return 1
    if ! flock -x 8; then
        exec 8>&-
        return 1
    fi
    if [ ! -f "$lock" ] || [ -L "$lock" ]; then
        exec 8>&-
        return 1
    fi
    return 0
}

# Validate the reset set before touching any entry. Unknown filesystem
# objects retain the queue for explicit recovery, never follow links.
gf_wan_queue_files_owned() (
    local qdir="$1" entry name
    [ -d "$qdir" ] && [ ! -L "$qdir" ] || return 1
    set +f
    for entry in "$qdir"/* "$qdir"/.[!.]* "$qdir"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        name=${entry##*/}
        case "$name" in ev-*|.ev.tmp.*|.seq.tmp.*|.seq|.seq.lock) ;;
            *) return 1;;
        esac
        [ ! -L "$entry" ] || return 1
        if [ ! -f "$entry" ]; then
            # An in-progress native publication may rename a temp file.
            case "$name" in
                .ev.tmp.*|.seq.tmp.*) [ ! -e "$entry" ] && [ ! -L "$entry" ] || return 1;;
                *) return 1;;
            esac
        fi
    done
    return 0
)

gf_wan_queue_reset() (
    local qdir="$GF_RUN/dhcp-events"
    [ ! -L "$qdir" ] || return 1
    [ -e "$qdir" ] || return 0
    gf_wan_queue_lock "$qdir" || return 1
    gf_wan_queue_files_owned "$qdir" || return 1
    rm -f "$qdir"/ev-* "$qdir"/.ev.tmp.* "$qdir"/.seq.tmp.* "$qdir"/.seq
)

gf_l3_wan_dhcp_start() {
    local lib="${GF_LIB_ROOT:-/usr/lib/gateway-failover}" pid id n=0 poll_t0=""
    mkdir -p "$GF_RUN/dhcp-events" || return 1
    [ ! -e "$GF_RUN/udhcpc.pid" ] && [ ! -L "$GF_RUN/udhcpc.pid" ] &&
        [ ! -e "$GF_RUN/udhcpc.identity" ] && [ ! -L "$GF_RUN/udhcpc.identity" ] || return 1
    gf_wan_queue_reset || return 1
    # Keep the actual client in foreground mode but start it asynchronously.
    # BusyBox -b may acquire a lease before daemonizing and change its PID
    # after the bound callback; a single PID for its lifetime avoids this.
    # Publish the child's identity before exec: an immediate DHCP offer or
    # deconfig callback must never precede the controller's ownership record.
    (
        IFS= read -r self_stat < /proc/self/stat || exit 1
        self_pid=${self_stat%% *}
        self_id=$(gf_identity "$self_pid") || exit 1
        wait_identity=0
        id_t0=$(gf_l3_poll_now 2>/dev/null || :)
        until [ "$(cat "$GF_RUN/udhcpc.identity" 2>/dev/null || :)" = "$self_id" ]; do
            [ "$wait_identity" -lt 100 ] && ! gf_l3_poll_expired "$id_t0" 5000 || exit 1
            wait_identity=$((wait_identity+1)); gf_l3_sleep_ms 50
        done
        exec /sbin/udhcpc -f -p "$GF_RUN/udhcpc.pid" -s "$lib/wan-dhcp.script" \
            -i "$GF_WAN" -t 10 -T 2 -A 5
    ) </dev/null >/dev/null 2>&1 &
    pid=$!
    id=$(gf_identity "$pid" 2>/dev/null) || return 1
    if ! printf '%s\n' "$id" > "$GF_RUN/udhcpc.identity.tmp" ||
        ! mv "$GF_RUN/udhcpc.identity.tmp" "$GF_RUN/udhcpc.identity"; then
        gf_wan_client_stop "$pid" "$id" || :
        return 1
    fi
    poll_t0=$(gf_l3_poll_now 2>/dev/null || :)
    until [ "$(gf_l3_wan_dhcp_pid 2>/dev/null || :)" = "$pid" ]; do
        if gf_wan_client_exited "$pid" "$id" || [ "$n" -ge 100 ] || gf_l3_poll_expired "$poll_t0" 5000; then
            gf_wan_client_stop "$pid" "$id" && gf_l3_wan_dhcp_stop || :
            return 1
        fi
        n=$((n+1)); gf_l3_sleep_ms 50
    done
}

# Teardown all WAN-dependent kernel resources (address on eth1.4094, WAN routes
# in table 203, and rule 10304) cleanly on deconfig/lease loss/failure, while
# preserving LAN gateway 172.24.0.1 and firewall isolation during FAILOVER.
gf_wan_deconfig_apply() {
    local has_lan_route=0 rules lan_rule
    gf_wan_reconcile_mark "deconfig" || return 1
    rules=$(gf_rules_read) || return 1
    lan_rule=$(gf_rule_at "$rules" "$GF_RULE") || return 1
    if [ -n "$lan_rule" ]; then
        gf_rule_matches "$lan_rule" "$GF_RULE" "$GF_NET" || return 1
        has_lan_route=1
    fi
    gf_rule_remove_owned "$((GF_RULE+1))" "" || return 1
    gf_table_clear_owned || return 1
    if [ "$has_lan_route" = 1 ]; then
        gf_ip -4 route add "$GF_NET" dev "$GF_LAN" scope link table "$GF_TABLE" || return 1
    fi
    gf_wan_addrs_clear_owned || return 1
    gf_wan_unleased_kernel_verify || return 1
    if [ "$has_lan_route" = 1 ]; then
        gf_wan_routing_degraded_verify || return 1
    fi
    rm -f "$GF_RUN/wan.applied" "$GF_RUN/wan.lease" "$GF_RUN/wan.received" || return 1
    GF_WAN_IP="" GF_WAN_PREFIX="" GF_WAN_NET="" GF_UPSTREAM=""
    GF_WAN_LEASE_DNS="" GF_WAN_EXPIRES=""
    gf_wan_reconcile_clear
}

gf_wan_addr_exact() {
    local addresses
    addresses=$(gf_ip -4 addr show dev "$GF_WAN") || return 1
    printf '%s\n' "$addresses" | awk -v expected="$1" '
        $1=="inet" {n++; if($2!=expected) bad=1}
        END {exit !(n==1&&!bad)}'
}

# Read-only eligibility for an expiry-only renewal. The controller has
# already verified the fence and exclusive ownership before servicing DHCP.
# Any missing or stale state takes the normal reconciliation path.
gf_wan_refresh_eligible() (
    local ip="$1" prefix="$2" gateway="$3" dns="$4" net="$5"
    gf_wan_applied_load || return 1
    [ "$GF_WAN_IP" = "$ip" ] && [ "$GF_WAN_PREFIX" = "$prefix" ] &&
        [ "$GF_UPSTREAM" = "$gateway" ] && [ "$GF_WAN_NET" = "$net" ] &&
        [ "$GF_WAN_LEASE_DNS" = "$dns" ] || return 1
    [ "$(gf_forwarding_get)" = 1 ] &&
        gf_wan_addr_exact "$ip/$prefix" &&
        gf_firewall_verify && gf_routing_verify current &&
        gf_routing_paths_verify
)

# A successful refresh only publishes the new lease expiry. No route/rule,
# address, firewall, DNS signal or acceleration operation is performed.
# Once publication starts, a failure is not permission to attempt a
# different path; the reconcile marker remains for normal recovery.
gf_wan_refresh_expiry() {
    local ip="$1" prefix="$2" gateway="$3" dns="$4" deadline="$5"
    gf_wan_reconcile_mark "refresh:$ip/$prefix:$gateway" || return 1
    gf_wan_deadline_live "$deadline" &&
        gf_wan_received_save "$ip" "$prefix" "$gateway" "$dns" "$deadline" &&
        gf_wan_applied_save "$ip" "$prefix" "$gateway" "$dns" "$deadline" &&
        gf_wan_applied_matches "$ip" "$prefix" "$gateway" "$dns" "$deadline" &&
        gf_wan_reconcile_clear
}

# Reconcile a validated WAN lease (ip, prefix, gw, dns) into kernel state on
# BOTH bound AND renew (including subsequent bound events, IP/prefix/gateway
# changes, and re-acquisition after deconfig).
# Publishes wan.applied ONLY AFTER kernel address + routing updates succeed!
# On partial failure, compensates cleanly via gf_wan_deconfig_apply.
gf_wan_lease_apply() {
    local new_ip="$1" new_prefix="$2" new_gw="$3" new_dns="${4:-}" routing_mode="${5:-auto}" deadline="${6:-}"
    local new_net want_routing=0 rules dns_id dns_pid
    new_net=$(gf_wan_lease_validate "$new_ip" "$new_prefix" "$new_gw") || return 1
    gf_wan_deadline_live "$deadline" || return 1
    case "$routing_mode" in active|address-only|auto) ;; *) return 1;; esac
    if [ "$routing_mode" = active ] &&
        gf_wan_refresh_eligible "$new_ip" "$new_prefix" "$new_gw" "$new_dns" "$new_net"; then
        gf_wan_refresh_expiry "$new_ip" "$new_prefix" "$new_gw" "$new_dns" "$deadline"
        return $?
    fi
    # The durable-in-RAM intent must precede either receipt publication or
    # kernel changes. A killed worker cannot leave a new received lease
    # looking like a fully applied, stable generation.
    gf_wan_reconcile_mark "applying:$new_ip/$new_prefix:$new_gw" || return 1
    gf_wan_received_save "$new_ip" "$new_prefix" "$new_gw" "$new_dns" "$deadline" || return 1

    if [ "$routing_mode" = active ]; then
        want_routing=1
    elif [ "$routing_mode" = address-only ]; then
        want_routing=0
    else
        rules=$(gf_rules_read) || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        if [ -n "$(gf_rule_at "$rules" "$GF_RULE")" ] || [ "$(gf_forwarding_get)" = 1 ]; then
            want_routing=1
        fi
    fi

    # 1. Reconcile exact IPv4 address on eth1.4094 (remove any other owned IPs).
    if ! gf_has_addr "$GF_WAN" "$new_ip/$new_prefix"; then
        gf_wan_addrs_clear_owned &&
            gf_ip -4 addr add "$new_ip/$new_prefix" dev "$GF_WAN" &&
            gf_has_addr "$GF_WAN" "$new_ip/$new_prefix" || {
            gf_wan_deconfig_apply >/dev/null 2>&1 || :
            return 1
        }
    else
        # Remove any stale secondary IPv4 addresses if present.
        local addrs cidr
        addrs=$(gf_ip -4 addr show dev "$GF_WAN") || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        for cidr in $(printf '%s\n' "$addrs" | awk -v keep="$new_ip/$new_prefix" '$1=="inet" && $2!=keep {print $2}'); do
            gf_addr_remove "$GF_WAN" "$cidr" || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        done
    fi

    # 2. Reconcile routing table 203 and RPDB rules 10303/10304 if routing is active
    # (covers renew, re-bound after deconfig, IP change, prefix change, gateway change).
    if [ "$want_routing" = 1 ]; then
        rules=$(gf_rules_read) || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        gf_policy_precedence "$rules" || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        gf_rule_remove_owned "$((GF_RULE+1))" "" || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        gf_table_clear_owned || { gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
        GF_WAN_IP=$new_ip GF_WAN_PREFIX=$new_prefix GF_WAN_NET=$new_net GF_UPSTREAM=$new_gw
        if ! gf_routing_install_current; then
            gf_wan_deconfig_apply >/dev/null 2>&1 || :
            return 1
        fi
    fi

    # Publish only after verification, never while the kernel is partial.
    if ! gf_wan_addr_exact "$new_ip/$new_prefix" ||
        ! gf_wan_deadline_live "$deadline" ||
        ! gf_wan_applied_save "$new_ip" "$new_prefix" "$new_gw" "$new_dns" "$deadline" ||
        ! gf_wan_applied_matches "$new_ip" "$new_prefix" "$new_gw" "$new_dns" "$deadline"; then
        gf_wan_deconfig_apply >/dev/null 2>&1 || :
        return 1
    fi
    if [ "$want_routing" = 1 ]; then
        # Refresh dnsmasq upstream sockets if running so locally originated DNS
        # selects the current WAN source IP and table 203 route cleanly.
        if dns_id=$(gf_dns_record_identity 2>/dev/null); then
            dns_pid=${dns_id%% *}
            if gf_dns_client_matches "$dns_pid" "$dns_id"; then
                kill -HUP "$dns_pid" 2>/dev/null || :
            fi
        fi
    fi
    gf_wan_reconcile_clear
}

# Drain serialized WAN DHCP events published by wan-dhcp.script.
# Caller MUST hold ax53-network.lock.
# context_mode:
#   claim    — called during takeover/restore claim-gateway (before start-routing)
#   runtime  — called during active stable:FAILOVER
gf_wan_event_read() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    local file="$1" name="${1##*/}" bytes
    [ "${#name}" -eq 11 ] && [ "${name#ev-}" != "$name" ] || return 1
    case "${name#ev-}" in *[!0-9]*|'') return 1;; esac
    bytes=$(wc -c < "$file") || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 512 ] || return 1
    LC_ALL=C awk -F= -v bytes="$bytes" -v seq="${name#ev-}" -v wan="$GF_WAN" '
        NR==1 {keys[1]="seq";keys[2]="event";keys[3]="client_identity";
               keys[4]="interface";keys[5]="ip";keys[6]="subnet";
               keys[7]="router";keys[8]="dns";keys[9]="lease";keys[10]="timestamp"}
        {if (NF!=2 || $1!=keys[NR]) bad=1; v[$1]=$2; lines[NR]=$0; size+=length($0)+1}
        END {
            if(NR!=10 || size!=bytes || bad || ("x" v["seq"])!=("x" seq) ||
               v["client_identity"]!~/^[1-9][0-9]* [1-9][0-9]*$/ ||
               v["interface"]!=wan ||
               v["event"]!~/^(bound|renew|deconfig|leasefail|nak)$/ ||
               v["timestamp"]!~/^[0-9]+$/ ||
               (v["lease"]!="" && v["lease"]!~/^[0-9]+$/)) exit 1
            for(i=1;i<=10;i++) print lines[i]
        }' "$file"
}
# Compatibility predicate for existing callers/fixtures.
gf_wan_event_valid() { gf_wan_event_read "$1" >/dev/null; }

gf_wan_process_events() {
    local context_mode="${1:-runtime}" qdir="$GF_RUN/dhcp-events" active_id evf record queue
    local ev="" cid="" iface="" eip="" esub="" egw="" edns="" elease="" ets="" k v pre="" rc=0 last_rc=0 deadline
    case "$context_mode" in claim|runtime) ;; *) return 1;; esac
    [ "$GF_WAN_MODE" = dhcp ] || return 0
    queue=$(gf_wan_queue_state) || return 1
    case "$queue" in empty) return 0;; pending) ;; *) return 1;; esac
    # An unreadable identity is not proof that a callback is stale.
    # Leave pending events for the verified restart path.
    active_id=$(gf_l3_wan_dhcp_identity 2>/dev/null) || return 1
    [ -n "$active_id" ] || return 1

    for evf in "$qdir"/ev-*; do
        [ -f "$evf" ] && [ ! -L "$evf" ] || continue
        if ! record=$(gf_wan_event_read "$evf"); then
            rm -f "$evf" || return 1
            last_rc=1
            continue
        fi
        ev="" cid="" iface="" eip="" esub="" egw="" edns="" elease="" ets=""
        while IFS='=' read -r k v; do
            case "$k" in
                event) ev=$v;;
                client_identity) cid=$v;;
                interface) iface=$v;;
                ip) eip=$v;;
                subnet) esub=$v;;
                router) egw=$v;;
                dns) edns=$v;;
                lease) elease=$v;;
                timestamp) ets=$v;;
            esac
        done <<EOF
$record
EOF

        # Keep the event until the mutation/compensation finishes. If the
        # controller is killed before the reconcile marker is written, the
        # next controller must still see this event rather than lose it.
        [ "$(gf_l3_wan_dhcp_identity 2>/dev/null || :)" = "$active_id" ] || return 1
        if [ -z "$cid" ] || [ "$cid" != "$active_id" ] ||
            [ "$iface" != "$GF_WAN" ]; then
            rm -f "$evf" || return 1
            continue
        fi

        case "$ev" in
            deconfig|leasefail|nak)
                # Never acknowledge loss of a lease if deconfiguration
                # failed before it could even publish a recovery marker.
                gf_wan_deconfig_apply || return 1
                ;;
            bound|renew)
                if ! deadline=$(gf_wan_event_deadline "$ets" "$elease"); then
                    rm -f "$evf" || return 1
                    last_rc=1
                    continue
                fi
                if [ -z "$eip" ] || [ -z "$esub" ] || [ -z "$egw" ] || ! pre=$(gf_mask_to_prefix "$esub"); then
                    rm -f "$evf" || return 1
                    last_rc=1
                    continue
                fi
                # Semantic rejection is not a failed kernel mutation.
                # Validate before applying so invalid offers cannot block
                # later valid events indefinitely.
                if ! gf_wan_lease_validate "$eip" "$pre" "$egw" >/dev/null; then
                    rm -f "$evf" || return 1
                    last_rc=1
                    continue
                fi
                case "$edns" in
                    *[!0-9.\ ]*) rm -f "$evf" || return 1; last_rc=1; continue;;
                esac
                rc=0
                if [ "$context_mode" = claim ]; then
                    gf_wan_lease_apply "$eip" "$pre" "$egw" "$edns" address-only "$deadline" || rc=$?
                else
                    gf_wan_lease_apply "$eip" "$pre" "$egw" "$edns" active "$deadline" || rc=$?
                fi
                if [ "$rc" -ne 0 ]; then
                    # A successfully compensated mutation can retire the
                    # event. Otherwise preserve it even if marker creation
                    # failed; a later callback must not hide that failure.
                    [ ! -e "$GF_RUN/wan.applied" ] && [ ! -L "$GF_RUN/wan.applied" ] &&
                        [ ! -e "$GF_RUN/wan.received" ] && [ ! -L "$GF_RUN/wan.received" ] &&
                        [ ! -e "$GF_RUN/wan.reconcile" ] && [ ! -L "$GF_RUN/wan.reconcile" ] &&
                        gf_wan_unleased_kernel_verify || return "$rc"
                    last_rc="$rc"
                fi
                ;;
        esac
        # A failed mutation with a surviving reconcile marker must be
        # repaired before another lease event can replace its evidence.
        [ ! -e "$GF_RUN/wan.reconcile" ] && [ ! -L "$GF_RUN/wan.reconcile" ] || return 1
        rm -f "$evf" || return 1
    done
    return "$last_rc"
}

# Derive one lease lifecycle state from the actual records and native client.
# Read only: callers retain the exclusive gateway lock for recovery.
# A missing applied record is normal only while no WAN resources remain.
# Canonical sequence counter shared by the event publisher and reader.
# A missing counter represents generation zero only; an existing counter
# must contain exactly one decimal record, with no trailing data.
gf_wan_sequence_read() (
    local file="$1" bytes value
    [ ! -L "$file" ] || return 1
    if [ ! -e "$file" ]; then echo 0; return 0; fi
    [ -f "$file" ] && [ -r "$file" ] || return 1
    # The publisher replaces .seq atomically. Pin the inode for both
    # byte-count and content checks so a concurrent rename cannot mix
    # records (especially when the decimal width changes).
    exec 7<"$file" || return 1
    [ -f /proc/self/fd/7 ] || return 1
    bytes=$(wc -c < /proc/self/fd/7) || return 1
    [ "$bytes" -ge 2 ] && [ "$bytes" -le 9 ] || return 1
    IFS= read -r value <&7 || return 1
    case "$value" in ''|0*|*[!0-9]*) return 1;; esac
    [ "$bytes" -eq $((${#value}+1)) ] || return 1
    printf '%s\n' "$value"
)

# Inspect published names before reading the counter: publication commits the
# counter first, then the event. A concurrent callback cannot make an already
# enumerated event exceed a later counter read. The controller owns reset.
# Return the largest generation, or zero for an empty queue.
gf_wan_queue_latest() {
    local qdir="$1" event name digits latest=0
    for event in "$qdir"/ev-*; do
        [ -e "$event" ] || [ -L "$event" ] || continue
        [ -f "$event" ] && [ ! -L "$event" ] || return 2
        name=${event##*/}
        digits=${name#ev-}
        [ "${#digits}" -eq 8 ] || return 1
        case "$digits" in *[!0-9]*) return 1;; esac
        # Decimal conversion without a subprocess or octal interpretation.
        while [ "${digits#0}" != "$digits" ]; do digits=${digits#0}; done
        [ -n "$digits" ] || return 1
        if [ "$digits" -gt "$latest" ]; then latest=$digits; fi
    done
    printf '%s\n' "$latest"
}

# Publisher runs under the queue flock. Gaps after interrupted publication
# are allowed, but a regressed counter may never overwrite a queued event.
gf_wan_sequence_next() {
    local qdir="$1" cur latest
    gf_wan_queue_files_owned "$qdir" || return 1
    latest=$(gf_wan_queue_latest "$qdir") || return 1
    cur=$(gf_wan_sequence_read "$qdir/.seq") || return 1
    [ "$cur" -lt 99999999 ] && [ "$latest" -le "$cur" ] || return 1
    printf '%s\n' "$((cur+1))"
}

gf_wan_queue_state() {
    local qdir="$GF_RUN/dhcp-events" latest seq rc=0
    if [ -L "$qdir" ]; then echo invalid; return 0; fi
    if [ ! -e "$qdir" ]; then echo empty; return 0; fi
    if [ ! -d "$qdir" ] || [ ! -r "$qdir" ] || [ ! -x "$qdir" ]; then
        echo invalid
        return 0
    fi
    gf_wan_queue_files_owned "$qdir" || { echo invalid; return 0; }
    if [ -L "$qdir/.seq.lock" ] ||
        { [ -e "$qdir/.seq.lock" ] && [ ! -f "$qdir/.seq.lock" ]; }; then
        echo invalid
        return 0
    fi
    latest=$(gf_wan_queue_latest "$qdir") || rc=$?
    case "$rc" in
        0) ;;
        1) echo corrupt; return 0;;
        *) echo invalid; return 0;;
    esac
    if ! seq=$(gf_wan_sequence_read "$qdir/.seq") ||
        [ "$seq" -ge 99999999 ] || [ "$latest" -gt "$seq" ]; then
        echo corrupt
    elif [ "$latest" -gt 0 ]; then
        echo pending
    else
        echo empty
    fi
}

# In the lease acquisition window, the owned LAN rule/route can still be
# present but the WAN address, WAN source rule and default route must not be.
gf_wan_unleased_kernel_verify() {
    local rules routes entry expected=empty
    gf_wan_ipv4_empty || return 1
    rules=$(gf_rules_read) || return 1
    routes=$(gf_table_read) || return 1
    entry=$(gf_rule_at "$rules" "$((GF_RULE+1))") || return 1
    [ -z "$entry" ] || return 1
    gf_policy_precedence "$rules" && gf_routing_refs_owned "$rules" || return 1
    entry=$(gf_rule_at "$rules" "$GF_RULE") || return 1
    if [ -n "$entry" ]; then
        gf_rule_matches "$entry" "$GF_RULE" "$GF_NET" || return 1
        expected=lan
    fi
    gf_routing_table_inventory "$routes" "$expected" >/dev/null
}

gf_wan_runtime_state() (
    local queue
    [ "$GF_WAN_MODE" = dhcp ] || { echo static; return 0; }
    queue=$(gf_wan_queue_state) || return 1
    case "$queue" in invalid) echo invalid-queue; return 0;; corrupt) echo corrupt-queue; return 0;; esac
    if [ -e "$GF_RUN/wan.reconcile" ] || [ -L "$GF_RUN/wan.reconcile" ]; then
        echo reconcile
    elif ! gf_l3_wan_dhcp_identity >/dev/null 2>&1; then
        echo client-lost
    elif [ "$queue" = pending ]; then
        echo events
    elif [ -e "$GF_RUN/wan.lease" ] || [ -L "$GF_RUN/wan.lease" ]; then
        echo legacy-lease-record
    elif [ -e "$GF_RUN/wan.applied" ] || [ -L "$GF_RUN/wan.applied" ]; then
        # Load one canonical record. Distinguish an invalid receipt from
        # a valid receipt whose associated kernel resources have drifted.
        if ! gf_wan_applied_load; then
            echo lease-invalid
        elif gf_wan_addr_exact "$GF_WAN_IP/$GF_WAN_PREFIX" &&
            gf_routing_verify current; then
            echo leased
        else
            echo lease-kernel-drift
        fi
    elif [ -e "$GF_RUN/wan.received" ] || [ -L "$GF_RUN/wan.received" ]; then
        echo reconcile
    elif gf_wan_unleased_kernel_verify; then
        echo acquiring
    else
        echo unleased-kernel-drift
    fi
)

gf_wan_runtime_work_pending() {
    local state
    state=$(gf_wan_runtime_state) || return 0
    case "$state" in static|leased|acquiring) return 1;; *) return 0;; esac
}

# All retries enter through the existing serialized reconciliation path.
# Never overwrite an unknown event directory or follow a foreign record.
gf_wan_restart_acquisition() {
    gf_l3_wan_dhcp_stop && gf_wan_deconfig_apply && gf_l3_wan_dhcp_start
}

gf_wan_service_runtime() {
    local state rc=0
    state=$(gf_wan_runtime_state) || return 1
    case "$state" in
        static|leased|acquiring) return 0;;
        invalid-queue) return 1;;
        reconcile|client-lost|lease-invalid|unleased-kernel-drift|lease-kernel-drift|legacy-lease-record|corrupt-queue)
            gf_wan_restart_acquisition || return 1;;
        events) ;;
        *) return 1;;
    esac
    gf_wan_process_events runtime || rc=$?
    # A valid renewal is consumed before deciding that a lease expired.
    # Failed partial apply retains its reconcile evidence for the next tick.
    state=$(gf_wan_runtime_state) || return 1
    case "$state" in
        lease-invalid|unleased-kernel-drift|lease-kernel-drift|legacy-lease-record)
            gf_wan_restart_acquisition || return 1;;
        invalid-queue|corrupt-queue|reconcile|client-lost) return 1;;
        static|leased|acquiring|events) ;;
        *) return 1;;
    esac
    return "$rc"
}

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
    gf_chain_absent "$1" "$2" || return 1
    gf_ipt -t "$1" -N "$2"
}

# Canonical controller-owned firewall operations. No kernel writes here.
# Inputs come from the validated platform/control profile.
gf_firewall_operations() {
    local input_pos=1 forward_pos=1
    if [ -n "${GF_CONTROL_IF:-}" ]; then input_pos=2; forward_pos=3; fi
    printf '%s\n' \
        'filter -N AX53GF_IN' \
        'filter -N AX53GF_FWD' \
        'nat -N AX53GF_NAT' \
        "filter -A AX53GF_IN -i $GF_WAN -m state --state ESTABLISHED,RELATED -j ACCEPT" \
        "filter -A AX53GF_IN -i $GF_WAN -j DROP" \
        "filter -A AX53GF_IN -d $GF_GW/32 -i $GF_LAN -p udp -m udp --dport 53 -j ACCEPT" \
        "filter -A AX53GF_IN -d $GF_GW/32 -i $GF_LAN -p tcp -m tcp --dport 53 -j ACCEPT" || return 1
    if [ -n "$GF_LEGACY_DNS" ]; then
        printf '%s\n' \
            "filter -A AX53GF_IN -d $GF_LEGACY_DNS/32 -i $GF_LAN -p udp -m udp --dport 53 -j ACCEPT" \
            "filter -A AX53GF_IN -d $GF_LEGACY_DNS/32 -i $GF_LAN -p tcp -m tcp --dport 53 -j ACCEPT" || return 1
    fi
    printf '%s\n' \
        "filter -A AX53GF_IN -i $GF_LAN -p udp -m udp --dport 67 -j ACCEPT" \
        'filter -A AX53GF_IN -j RETURN' \
        "filter -A AX53GF_FWD -s $GF_NET -i $GF_LAN -o $GF_WAN -j ACCEPT" \
        "filter -A AX53GF_FWD -d $GF_NET -i $GF_WAN -o $GF_LAN -m state --state ESTABLISHED,RELATED -j ACCEPT" \
        'filter -A AX53GF_FWD -j DROP' \
        "nat -A AX53GF_NAT -s $GF_NET -o $GF_WAN -j MASQUERADE" \
        "filter -I INPUT $input_pos -j AX53GF_IN" \
        "filter -I FORWARD $forward_pos -j AX53GF_FWD" \
        'nat -I POSTROUTING 1 -j AX53GF_NAT'
}

# Native iptables-restore --noflush candidate, one COMMIT per table.
# Rendering does not grant permission to apply; kernel semantics still
# require isolated qualification. Never emit global chain policies/flushes.
gf_firewall_restore_plan() {
    local table="$1" ops
    case "$table" in filter|nat) ;; *) return 1;; esac
    ops=$(gf_firewall_operations) || return 1
    # Render only after validating the entire operation stream. A missing
    # chain, duplicate operation or incomplete hook set must not produce a
    # syntactically valid but incomplete native batch.
    printf '%s\n' "$ops" | LC_ALL=C awk -v selected="$table" '
        BEGIN {
            tables["AX53GF_IN"]="filter"; parents["AX53GF_IN"]="INPUT"
            tables["AX53GF_FWD"]="filter"; parents["AX53GF_FWD"]="FORWARD"
            tables["AX53GF_NAT"]="nat"; parents["AX53GF_NAT"]="POSTROUTING"
        }
        {
            if($1!="filter" && $1!="nat"){bad=1;next}
            if(seen[$0]++){bad=1;next}
            if($2=="-N" && NF==3 && tables[$3]==$1){
                if(decl[$3]++)bad=1
                row=":" $3 " - [0:0]"
            } else if($2=="-A" && NF>=5 && tables[$3]==$1 && decl[$3]==1){
                if(hooks[$3])bad=1
                rules[$3]++
                row=$0; sub(/^[^ ]+ /,"",row)
            } else if($2=="-I" && NF==6 && $4~/^[1-9][0-9]*$/ &&
                      $5=="-j" && tables[$6]==$1 && parents[$6]==$3 &&
                      decl[$6]==1 && rules[$6]>0){
                if(hooks[$6]++)bad=1
                row=$0; sub(/^[^ ]+ /,"",row)
            } else {bad=1;next}
            if($1==selected)out[++n]=row
        }
        END {
            for(c in tables)if(decl[c]!=1||rules[c]<1||hooks[c]!=1)bad=1
            if(bad||!n)exit 1
            print "*" selected
            for(i=1;i<=n;i++)print out[i]
            print "COMMIT"
        }'
}

# Compare unrelated rules exactly, including order and default policies.
# Only our three chains and their exact authorized hooks are excluded.
gf_firewall_unowned_snapshot() {
    local table="$1" listing
    case "$table" in filter|nat) ;; *) return 1;; esac
    listing=$(gf_ipt -t "$table" -S) || return 1
    printf '%s\n' "$listing" | awk -v table="$table" '
        table=="filter" && ($1=="-N" || $1=="-A") && ($2=="AX53GF_IN" || $2=="AX53GF_FWD") {next}
        table=="nat" && ($1=="-N" || $1=="-A") && $2=="AX53GF_NAT" {next}
        table=="filter" && ($0=="-A INPUT -j AX53GF_IN" || $0=="-A FORWARD -j AX53GF_FWD") {next}
        table=="nat" && $0=="-A POSTROUTING -j AX53GF_NAT" {next}
        {print}'
}

gf_firewall_snapshot_matches() {
    local actual
    actual=$(gf_firewall_unowned_snapshot "$1") || return 1
    [ "$actual" = "$2" ]
}

# The native backend may commit filter before nat fails. Compensate only
# the resources that were proven absent before the attempted transaction.
# No global restore or deletion of foreign references is permitted.
gf_firewall_restore_compensate() {
    local filter_before="$1" nat_before="$2"
    gf_lock_owned_by_ancestor "${GF_RUN_ROOT:-/var/run}/ax53-network.lock" &&
        ax53_vendor_quiescent && [ "$(gf_forwarding_get)" = 0 ] || return 1
    gf_firewall_snapshot_matches filter "$filter_before" &&
        gf_firewall_snapshot_matches nat "$nat_before" || return 1
    gf_remove_chain nat POSTROUTING AX53GF_NAT &&
        gf_remove_chain filter FORWARD AX53GF_FWD &&
        gf_remove_chain filter INPUT AX53GF_IN || return 1
    gf_chain_absent filter AX53GF_IN &&
        gf_chain_absent filter AX53GF_FWD &&
        gf_chain_absent nat AX53GF_NAT &&
        gf_firewall_snapshot_matches filter "$filter_before" &&
        gf_firewall_snapshot_matches nat "$nat_before" &&
        [ "$(gf_forwarding_get)" = 0 ]
}

# Candidate backend, deliberately not selected by production transitions.
# Return 1 for a rejected or compensated attempt; return 2 if ownership
# or compensation cannot be established. Neither is authorization to route.
gf_firewall_restore_apply_candidate() (
    local filter_before nat_before filter_plan nat_plan rules attempted=0
    gf_lock_owned_by_ancestor "${GF_RUN_ROOT:-/var/run}/ax53-network.lock" &&
        ax53_vendor_quiescent && [ "$(gf_forwarding_get)" = 0 ] || return 1
    if [ -n "${GF_CONTROL_IF:-}" ]; then gf_control_firewall_verify || return 1; fi
    rules=$(gf_rules_read) && gf_policy_precedence "$rules" || return 1
    gf_chain_absent filter AX53GF_IN &&
        gf_chain_absent filter AX53GF_FWD &&
        gf_chain_absent nat AX53GF_NAT || return 1
    filter_before=$(gf_firewall_unowned_snapshot filter) &&
        nat_before=$(gf_firewall_unowned_snapshot nat) || return 1
    filter_plan=$(gf_firewall_restore_plan filter) &&
        nat_plan=$(gf_firewall_restore_plan nat) || return 1
    printf '%s\n' "$filter_plan" | iptables-restore --noflush --test || return 1
    printf '%s\n' "$nat_plan" | iptables-restore --noflush --test || return 1
    gf_firewall_snapshot_matches filter "$filter_before" &&
        gf_firewall_snapshot_matches nat "$nat_before" &&
        gf_chain_absent filter AX53GF_IN && gf_chain_absent filter AX53GF_FWD &&
        gf_chain_absent nat AX53GF_NAT &&
        ax53_vendor_quiescent && [ "$(gf_forwarding_get)" = 0 ] || return 1
    attempted=1
    if printf '%s\n' "$filter_plan" | iptables-restore --noflush &&
        gf_firewall_snapshot_matches filter "$filter_before" &&
        gf_firewall_snapshot_matches nat "$nat_before" &&
        gf_chain_absent nat AX53GF_NAT &&
        ax53_vendor_quiescent && [ "$(gf_forwarding_get)" = 0 ] &&
        printf '%s\n' "$nat_plan" | iptables-restore --noflush &&
        gf_firewall_snapshot_matches filter "$filter_before" &&
        gf_firewall_snapshot_matches nat "$nat_before" &&
        gf_firewall_verify && [ "$(gf_forwarding_get)" = 0 ]; then
        return 0
    fi
    if [ "$attempted" = 1 ] &&
        gf_firewall_restore_compensate "$filter_before" "$nat_before"; then
        printf '%s\n' 'native firewall restore failed; owned changes compensated' >&2
        return 1
    fi
    printf '%s\n' 'native firewall restore failed; ownership or compensation unverified' >&2
    return 2
)

# Build-bound backend choice, covered by the existing runtime digest.
# No UCI, environment or CLI override. Promotion requires a separately
# reviewed source change after physical/native restore qualification.
gf_firewall_backend() {
    printf '%s\n' imperative
}

# Every takeover, restore and boot recovery uses this common entry point.
# Never retry another backend after a partially committed native attempt.
gf_l3_prepare_firewall() {
    local backend
    backend=$(gf_firewall_backend) || return 1
    case "$backend" in
        imperative) gf_firewall_apply_imperative;;
        native-restore) gf_firewall_restore_apply_candidate;;
        *) return 1;;
    esac
}

gf_firewall_apply_imperative() {
    local rules ops line table
    [ "$(gf_forwarding_get)" = 0 ] || return 1
    if [ -n "${GF_CONTROL_IF:-}" ]; then gf_control_firewall_verify || return 1; fi
    rules=$(gf_rules_read) && gf_policy_precedence "$rules" || return 1
    ops=$(gf_firewall_operations) || return 1
    # Keep imperative backend until the native restore backend is qualified.
    # Disable glob expansion and split only the generated, validated tokens.
    (
        set -f
        while IFS= read -r line; do
            set -- $line
            table="$1"; shift
            case "$table" in filter|nat) ;; *) return 1;; esac
            if [ "$1" = -N ]; then
                gf_chain_create "$table" "$2" || return 1
            elif [ "$table" = filter ]; then
                gf_ipt "$@" || return 1
            else
                gf_ipt -t "$table" "$@" || return 1
            fi
        done <<EOF
$ops
EOF
    )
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
gf_arp_announce_ip() {
    local ip="$1" t0="" t1="" dt_ms=0
    command -v arping >/dev/null || return 1
    if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
    arping -U -I "$GF_LAN" -c 1 "$ip" >/dev/null 2>&1 || return 1
    arping -A -I "$GF_LAN" -c 1 "$ip" >/dev/null 2>&1 || :
    gf_l3_sleep_ms 100
    arping -U -I "$GF_LAN" -c 1 "$ip" >/dev/null 2>&1 || :
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit net arp arping-announce 0 "$dt_ms"
    fi
}
gf_gateway_announce() {
    gf_arp_announce_ip "$GF_GW"
}
gf_legacy_announce() {
    [ -z "$GF_LEGACY_DNS" ] && return 0
    gf_arp_announce_ip "$GF_LEGACY_DNS"
}


# Initial DHCP admission is distinct from a stable routed lease. The
# queue, client identity, receipt and exact address must agree before
# the caller proceeds to the next ownership stage.
gf_wan_claim_ready() {
    # During the acquisition poll there is no candidate to inspect until
    # an applied receipt exists. Avoid repeated procfs/kernel reads.
    [ -f "$GF_RUN/wan.applied" ] && [ ! -L "$GF_RUN/wan.applied" ] &&
        [ ! -e "$GF_RUN/wan.reconcile" ] && [ ! -L "$GF_RUN/wan.reconcile" ] &&
        [ "$(gf_wan_queue_state)" = empty ] &&
        gf_l3_wan_dhcp_identity >/dev/null &&
        gf_wan_applied_load &&
        gf_wan_addr_exact "$GF_WAN_IP/$GF_WAN_PREFIX" &&
        [ "$(gf_wan_queue_state)" = empty ]
}

gf_l3_claim() {
    local n=0 t0="" t1="" dt_ms=0 start_sec="" now_sec="" elapsed_s=0 poll_t0=""
    gf_no_addr "$GF_LAN" "$GF_GW/24" || return 1
    gf_legacy_off || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        mkdir -p "$GF_RUN" || return 1
        gf_l3_wan_dhcp_stop || return 1
        gf_wan_lease_clear || return 1
        gf_wan_addrs_clear_owned || return 1
        gf_ip link set "$GF_WAN" up || return 1
        if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
        gf_l3_wan_dhcp_start || return 1
        start_sec=$(gf_wan_now 2>/dev/null || echo "")
        poll_t0=$(gf_l3_poll_now 2>/dev/null || :)
        while ! gf_wan_claim_ready 2>/dev/null; do
            gf_wan_process_events claim >/dev/null 2>&1 || :
            if gf_wan_claim_ready 2>/dev/null; then break; fi
            if gf_l3_poll_expired "$poll_t0" 15000; then
                gf_l3_wan_dhcp_stop || return 1
                gf_wan_deconfig_apply >/dev/null 2>&1 || :
                return 1
            fi
            if [ -n "$start_sec" ] && now_sec=$(gf_wan_now 2>/dev/null); then
                elapsed_s=$((now_sec - start_sec))
                [ "$elapsed_s" -lt 15 ] || { gf_l3_wan_dhcp_stop || return 1; gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
            fi
            [ "$n" -lt 150 ] || { gf_l3_wan_dhcp_stop || return 1; gf_wan_deconfig_apply >/dev/null 2>&1 || :; return 1; }
            n=$((n + 1)); gf_l3_sleep_ms 100
        done
        if command -v gf_telemetry_emit >/dev/null 2>&1; then
            t1=$(gf_mono_now_safe)
            dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
            gf_telemetry_emit net dhcp wan-dhcp-wait 0 "$dt_ms" "polls=$n"
        fi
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

# Shared native route/rule installer for takeover and lease reconciliation.
# The caller has already established exclusive ownership and isolation.
# Only accept an empty owned table and either an absent or exact LAN rule.
# No global flush, route replacement, or alteration of foreign priorities.
gf_routing_install_current() {
    local rules routes lan_rule wan_rule network
    network=$(gf_wan_lease_validate "$GF_WAN_IP" "$GF_WAN_PREFIX" "$GF_UPSTREAM") || return 1
    [ "$network" = "$GF_WAN_NET" ] || return 1
    gf_wan_addr_exact "$GF_WAN_IP/$GF_WAN_PREFIX" || return 1
    rules=$(gf_rules_read) || return 1
    routes=$(gf_table_read) || return 1
    [ -z "$routes" ] && gf_policy_precedence "$rules" || return 1
    lan_rule=$(gf_rule_at "$rules" "$GF_RULE") || return 1
    wan_rule=$(gf_rule_at "$rules" "$((GF_RULE+1))") || return 1
    [ -z "$wan_rule" ] || return 1
    if [ -n "$lan_rule" ]; then
        gf_rule_matches "$lan_rule" "$GF_RULE" "$GF_NET" || return 1
    fi
    gf_ip -4 route add "$GF_NET" dev "$GF_LAN" scope link table "$GF_TABLE" &&
        gf_ip -4 route add "$GF_WAN_NET" dev "$GF_WAN" scope link table "$GF_TABLE" &&
        gf_ip -4 route add default via "$GF_UPSTREAM" dev "$GF_WAN" table "$GF_TABLE" &&
        { [ -n "$lan_rule" ] || gf_ip -4 rule add priority "$GF_RULE" from "$GF_NET" lookup "$GF_TABLE"; } &&
        gf_ip -4 rule add priority "$((GF_RULE+1))" from "$GF_WAN_IP/32" lookup "$GF_TABLE" &&
        gf_routing_verify current
}

gf_l3_start_routing() {
    if [ "$GF_WAN_MODE" = dhcp ]; then
        gf_wan_process_events claim >/dev/null 2>&1 &&
            gf_wan_claim_ready || return 1
    else
        gf_l3_wan_active_load || return 1
    fi
    gf_routing_off && [ "$(gf_forwarding_get)" = 0 ] || return 1
    gf_routing_install_current && gf_forwarding_set 1 &&
        [ "$(gf_forwarding_get)" = 1 ]
}

# Exact native daemon identity; a PID or an arbitrary argument containing
# the config pathname alone is not authority to signal a process.
gf_dns_cmdline_matches() {
    LC_ALL=C awk -v config="$GF_RUN/dnsmasq.conf" '
        NR==1 && ($0=="dnsmasq" || $0=="/usr/sbin/dnsmasq") {daemon=1}
        previous=="-C" && $0==config {matched++}
        {previous=$0}
        END {exit !(daemon && matched==1)}'
}

gf_dns_client_matches() {
    local pid="$1" identity="$2"
    [ -n "$identity" ] && [ "$(gf_identity "$pid" 2>/dev/null || :)" = "$identity" ] || return 1
    [ -r "/proc/$pid/cmdline" ] &&
        tr '\000' '\n' < "/proc/$pid/cmdline" 2>/dev/null | gf_dns_cmdline_matches || return 1
    [ "$(gf_identity "$pid" 2>/dev/null || :)" = "$identity" ]
}

gf_dns_record_identity() {
    local pid recorded
    [ -f "$GF_RUN/dnsmasq.pid" ] && [ ! -L "$GF_RUN/dnsmasq.pid" ] &&
        [ -f "$GF_RUN/dnsmasq.identity" ] && [ ! -L "$GF_RUN/dnsmasq.identity" ] || return 1
    pid=$(cat "$GF_RUN/dnsmasq.pid") || return 1
    recorded=$(cat "$GF_RUN/dnsmasq.identity") || return 1
    case "$pid" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#pid}" -le 10 ] && [ "$pid" -gt 1 ] && [ "$pid" -le 2147483647 ] || return 1
    gf_dns_client_matches "$pid" "$recorded" || return 1
    [ "$(cat "$GF_RUN/dnsmasq.pid")" = "$pid" ] &&
        [ "$(cat "$GF_RUN/dnsmasq.identity")" = "$recorded" ] || return 1
    printf '%s\n' "$recorded"
}

gf_l3_dns_pid() {
    local identity
    identity=$(gf_dns_record_identity) || return 1
    printf '%s\n' "${identity%% *}"
}

gf_l3_dns_running() { gf_l3_dns_pid >/dev/null; }

gf_l3_dns_record() {
    local pid identity tmp
    [ -f "$GF_RUN/dnsmasq.pid" ] && [ ! -L "$GF_RUN/dnsmasq.pid" ] &&
        [ ! -e "$GF_RUN/dnsmasq.identity" ] && [ ! -L "$GF_RUN/dnsmasq.identity" ] || return 1
    pid=$(cat "$GF_RUN/dnsmasq.pid") || return 1
    identity=$(gf_identity "$pid") || return 1
    gf_dns_client_matches "$pid" "$identity" || return 1
    tmp=$(mktemp "$GF_RUN/dnsmasq.identity.tmp.XXXXXX") || return 1
    if ! printf '%s\n' "$identity" > "$tmp" || ! chmod 0600 "$tmp" ||
        ! mv "$tmp" "$GF_RUN/dnsmasq.identity"; then
        rm -f "$tmp"
        return 1
    fi
    gf_dns_record_identity >/dev/null
}

# Inspect only native dnsmasq processes using this exact owned config.
# Never signal a foreign daemon or interpret unreadable identity as exit.
gf_dns_owned_processes() {
    local f pid name identity
    for f in /proc/[0-9]*/comm; do
        [ -r "$f" ] || continue
        IFS= read -r name < "$f" 2>/dev/null || continue
        [ "$name" = dnsmasq ] || continue
        pid=${f#/proc/}; pid=${pid%/comm}
        identity=$(gf_identity "$pid" 2>/dev/null) || {
            [ ! -d "/proc/$pid" ] && continue
            return 1
        }
        if gf_dns_client_matches "$pid" "$identity"; then
            printf '%s\n' "$identity"
        elif [ -d "/proc/$pid" ] && [ ! -r "/proc/$pid/cmdline" ]; then
            return 1
        fi
    done
}

# DNS upstream selection:
# In DHCP mode, omit fixed @WAN_IP binding and force outgoing interface
# (@eth1.4094). Linux selects the active primary IPv4 on eth1.4094 as source,
# which matches RPDB rule 10304 -> table 203 -> upstream gateway, and updates
# seamlessly across DHCP lease IP changes!
gf_dns_config() {
    local dhcp_mode="${1:-full}" bind_wan="@$GF_WAN"
    case "$dhcp_mode" in
        full|dns-only) ;;
        *) return 1;;
    esac
    [ "$GF_WAN_MODE" = dhcp ] || bind_wan="@$GF_WAN_IP"
    cat <<EOF
interface=$GF_LAN
listen-address=$GF_GW${GF_LEGACY_DNS:+,$GF_LEGACY_DNS}
bind-interfaces
no-resolv
no-hosts
domain-needed
bogus-priv
edns-packet-max=1232
cache-size=500
server=$GF_DNS1$bind_wan
server=$GF_DNS2$bind_wan
EOF
    if [ "$dhcp_mode" = dns-only ]; then
        cat <<EOF
no-dhcp-interface=$GF_LAN
pid-file=$GF_RUN/dnsmasq.pid
EOF
    else
        cat <<EOF
dhcp-authoritative
dhcp-range=$GF_POOL_START,$GF_POOL_END,255.255.255.0,5m
dhcp-option=3,$GF_GW
dhcp-option=6,$GF_GW
dhcp-leasefile=$GF_RUN/dhcp.leases
pid-file=$GF_RUN/dnsmasq.pid
EOF
    fi
}

gf_dns_config_matches() {
    local expected actual mode="${1:-full}"
    actual=$(cat "$GF_RUN/dnsmasq.conf" 2>/dev/null) || return 1
    case "$mode" in
        full|dns-only)
            expected=$(gf_dns_config "$mode") || return 1
            [ "$expected" = "$actual" ];;
        any)
            if expected=$(gf_dns_config full 2>/dev/null) && [ "$expected" = "$actual" ]; then
                return 0
            fi
            expected=$(gf_dns_config dns-only) || return 1
            [ "$expected" = "$actual" ];;
        *) return 1;;
    esac
}

gf_l3_dns_mode_active() {
    gf_l3_dns_running 2>/dev/null || return 1
    if gf_dns_config_matches full 2>/dev/null; then
        printf '%s\n' full
        return 0
    elif gf_dns_config_matches dns-only 2>/dev/null; then
        printf '%s\n' dns-only
        return 0
    fi
    return 1
}

# Stage only validated native dnsmasq configuration in the controller-owned
# runtime directory. Both initial takeover and DHCP promotion use this path.
gf_dns_stage_file() {
    local mode="$1" target="$2" tmp_conf
    case "$target" in "$GF_RUN/dnsmasq.conf.staged"|"$GF_RUN/dnsmasq.conf.next") ;; *) return 1;; esac
    [ ! -L "$target" ] && { [ ! -e "$target" ] || [ -f "$target" ]; } || return 1
    mkdir -p "$GF_RUN" || return 1
    [ -d "$GF_RUN" ] && [ ! -L "$GF_RUN" ] || return 1
    tmp_conf=$(mktemp "$target.XXXXXX") || return 1
    if chmod 0600 "$tmp_conf" &&
        gf_dns_config "$mode" > "$tmp_conf" &&
        gf_dnsmasq --test -C "$tmp_conf" &&
        mv "$tmp_conf" "$target"; then
        return 0
    fi
    rm -f "$tmp_conf" "$target" || :
    return 1
}

gf_l3_prepare_dns_stage() {
    gf_dns_stage_file "${1:-full}" "$GF_RUN/dnsmasq.conf.staged" >/dev/null 2>&1
}

gf_l3_start_dns_mode() {
    local dhcp_mode="${1:-full}" t0="" t1="" dt_ms=0 staged_ok=0 f
    case "$dhcp_mode" in
        full|dns-only) ;;
        *) return 1;;
    esac
    for f in "$GF_RUN/dnsmasq.pid" "$GF_RUN/dnsmasq.identity"; do
        [ ! -e "$f" ] && [ ! -L "$f" ] || return 1
    done
    [ ! -L "$GF_RUN/dnsmasq.conf" ] && { [ ! -e "$GF_RUN/dnsmasq.conf" ] || [ -f "$GF_RUN/dnsmasq.conf" ]; } || return 1
    mkdir -p "$GF_RUN" && [ ! -L "$GF_RUN" ] || return 1
    umask 077
    if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
    gf_dns_config "$dhcp_mode" > "$GF_RUN/dnsmasq.conf" || return 1
    if [ -f "$GF_RUN/dnsmasq.conf.staged" ] && [ ! -L "$GF_RUN/dnsmasq.conf.staged" ] &&
        cmp -s "$GF_RUN/dnsmasq.conf" "$GF_RUN/dnsmasq.conf.staged" 2>/dev/null; then
        staged_ok=1
    fi
    rm -f "$GF_RUN/dnsmasq.conf.staged" 2>/dev/null || :
    { [ "$staged_ok" -eq 1 ] || gf_dnsmasq --test -C "$GF_RUN/dnsmasq.conf"; } &&
        gf_dnsmasq -C "$GF_RUN/dnsmasq.conf" &&
        gf_l3_dns_record && gf_l3_dns_running || return 1
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit net dns "dnsmasq-start-$dhcp_mode" 0 "$dt_ms" "staged=$staged_ok"
    fi
    gf_gateway_announce && gf_legacy_announce
}

gf_l3_start_dns() {
    gf_l3_start_dns_mode full
}

gf_l3_start_dns_only() {
    gf_l3_start_dns_mode dns-only
}

gf_l3_promote_dhcp() {
    local clock="${1:-${GF_CLOCK_FILE:-/proc/uptime}}" tmp_conf="" t0="" t1="" dt_ms=0
    gf_fallback_dhcp_wait_ready "$clock" || return 1
    [ ! -L "$GF_RUN/dnsmasq.conf" ] || return 1
    mkdir -p "$GF_RUN" || return 1
    if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
    tmp_conf="$GF_RUN/dnsmasq.conf.next"
    gf_dns_stage_file full "$tmp_conf" || return 1
    if ! gf_l3_stop_dns; then
        rm -f "$tmp_conf"
        return 1
    fi
    umask 077
    if chmod 0600 "$tmp_conf" && mv "$tmp_conf" "$GF_RUN/dnsmasq.conf" &&
        gf_dnsmasq -C "$GF_RUN/dnsmasq.conf" &&
        gf_l3_dns_record && gf_l3_dns_running && gf_dns_config_matches full; then
        if command -v gf_telemetry_emit >/dev/null 2>&1; then
            t1=$(gf_mono_now_safe)
            dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
            gf_telemetry_emit boot promote-dhcp promote-dhcp 0 "$dt_ms"
        fi
        gf_gateway_announce >/dev/null 2>&1 || :
        gf_legacy_announce >/dev/null 2>&1 || :
        return 0
    fi
    rm -f "$tmp_conf" 2>/dev/null || :
    gf_l3_stop_dns >/dev/null 2>&1 || :
    gf_l3_start_dns_only >/dev/null 2>&1 || :
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit boot compensate promote-rollback 1 "$dt_ms"
    fi
    return 1
}

gf_l3_stop_dns() {
    local identity pid birth processes t0="" t1="" dt_ms=0
    if command -v gf_mono_now_safe >/dev/null 2>&1; then t0=$(gf_mono_now_safe); fi
    # Stop an exact recorded generation first, then independently enumerate
    # orphan daemons. Retain records if stop or final readback fails.
    if identity=$(gf_dns_record_identity 2>/dev/null); then
        pid=${identity%% *}
        gf_owned_process_stop "$pid" "$identity" gf_wan_client_exited gf_dns_client_matches || return 1
    fi
    processes=$(gf_dns_owned_processes) || return 1
    if [ -n "$processes" ]; then
        while IFS=' ' read -r pid birth; do
            [ -n "$pid" ] && [ -n "$birth" ] || return 1
            gf_owned_process_stop "$pid" "$pid $birth" gf_wan_client_exited gf_dns_client_matches || return 1
        done <<EOF
$processes
EOF
    fi
    processes=$(gf_dns_owned_processes) || return 1
    [ -z "$processes" ] || return 1
    rm -f "$GF_RUN/dnsmasq.pid" "$GF_RUN/dnsmasq.identity" "$GF_RUN/dnsmasq.conf.staged" || return 1
    if command -v gf_telemetry_emit >/dev/null 2>&1; then
        t1=$(gf_mono_now_safe)
        dt_ms=$(gf_mono_diff_ms "$t0" "$t1")
        gf_telemetry_emit net dns dnsmasq-stop 0 "$dt_ms"
    fi
    return 0
}

# Stop routing and remove ALL controller-owned RPDB rules and table 203 routes
# even if wan.applied / wan.lease was already deleted by deconfig or lost!
gf_l3_stop_routing() {
    gf_forwarding_set 0 || return 1
    gf_rule_remove "$GF_RULE" "$GF_NET" || return 1
    if [ "$GF_WAN_MODE" = dhcp ]; then
        gf_rule_remove_owned "$((GF_RULE+1))" "" || return 1
        gf_table_clear_owned || return 1
    else
        if [ -n "$GF_WAN_IP" ]; then
            gf_rule_remove "$((GF_RULE+1))" "$GF_WAN_IP/32" || return 1
        else
            gf_rule_remove_owned "$((GF_RULE+1))" "" || return 1
        fi
        if [ -n "$GF_UPSTREAM" ]; then
            gf_route_remove default via "$GF_UPSTREAM" dev "$GF_WAN" || return 1
        fi
        if [ -n "$GF_WAN_NET" ]; then
            gf_route_remove "$GF_WAN_NET" dev "$GF_WAN" scope link || return 1
        fi
        gf_route_remove "$GF_NET" dev "$GF_LAN" scope link || return 1
    fi
    gf_routing_off
}

gf_remove_chain() {
    local table="$1" parent="$2" chain="$3" listing refs declared
    listing=$(gf_ipt -t "$table" -S) || return 1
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
        gf_l3_wan_dhcp_stop || return 1
        gf_legacy_release &&
        gf_addr_remove "$GF_LAN" "$GF_GW/24" &&
        gf_wan_addrs_clear_owned &&
        gf_wan_lease_clear
    else
        gf_l3_wan_dhcp_stop || return 1
        gf_legacy_release &&
        gf_addr_remove "$GF_LAN" "$GF_GW/24" &&
        { [ -z "$GF_WAN_IP" ] || gf_addr_remove "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX"; } &&
        gf_wan_lease_clear
    fi || return 1
    gf_remove_chain nat POSTROUTING AX53GF_NAT &&
    gf_remove_chain filter FORWARD AX53GF_FWD &&
    gf_remove_chain filter INPUT AX53GF_IN
}

gf_l3_recover() {
    gf_l3_wan_dhcp_stop || return 1
    gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release && gf_l3_off
}

gf_hook_first() {
    local table="$1" parent="$2" chain="$3" listing first
    listing=$(gf_ipt -t "$table" -S "$parent") || return 1
    first=$(printf '%s\n' "$listing" | awk '$1=="-A" {print;exit}')
    [ "$first" = "-A $parent -j $chain" ]
}

# Recovery may encounter a partially installed firewall. Verify only
# known declarations and a subset of the canonical rules, including table
# identity; a foreign jump or duplicate normalized rule is never owned.
# Unlike the stable verifier, missing rules and hook positions are allowed.
gf_firewall_partial_owned() {
    local table listing plan
    plan=$(gf_firewall_operations) || return 1
    [ -n "$plan" ] || return 1
    for table in filter nat; do
        listing=$(gf_ipt -t "$table" -S) || return 1
        printf '%s\n' "$listing" | LC_ALL=C awk -v table="$table" -v plan="$plan" '
            BEGIN {
                n=split(plan,rows,"\n")
                for(i=1;i<=n;i++){
                    nf=split(rows[i],f," ")
                    if(f[1]!=table)continue
                    if(f[2]=="-N" && nf==3){
                        chains[f[3]]=1
                        allowed["-N " f[3]]=1
                    } else if(f[2]=="-A" && (f[3] in chains)){
                        row=rows[i];sub(/^[^ ]+ /,"",row);allowed[row]=1
                    } else if(f[2]=="-I" && nf==6 && f[5]=="-j" && (f[6] in chains)){
                        allowed["-A " f[3] " -j " f[6]]=1
                    } else bad=1
                }
                for(c in chains)count++
                if(count!=(table=="filter"?2:1))bad=1
            }
            /AX53GF_/ {
                row=$0
                gsub(/RELATED,ESTABLISHED/,"ESTABLISHED,RELATED",row)
                if(!(row in allowed) || seen[row]++)bad=1
            }
            END{exit bad}' || return 1
    done
}

# Compare native -S output to the same canonical definition that supplies
# both apply backends. Readback remains independent kernel evidence; reject
# missing/duplicate chains, extra rules or foreign jump/goto references.
gf_firewall_verify() {
    local table listing plan
    if [ -n "${GF_CONTROL_IF:-}" ]; then gf_control_firewall_verify || return 1; fi
    plan=$(gf_firewall_operations) || return 1
    [ -n "$plan" ] || return 1
    for table in filter nat; do
        listing=$(gf_ipt -t "$table" -S) || return 1
        printf '%s\n' "$listing" | LC_ALL=C awk -v table="$table" -v plan="$plan" '
            BEGIN {
                n=split(plan,lines,"\n")
                for(i=1;i<=n;i++){
                    line=lines[i]
                    nf=split(line,f," ")
                    if(f[1]!=table)continue
                    c=f[3]
                    if(f[2]=="-N" && nf==3){owned[c]++;continue}
                    if(f[2]=="-A" && (c in owned)){
                        sub(/^[^ ]+ -A [^ ]+ /,"",line)
                        want[c,++total[c]]=line
                        continue
                    }
                    if(f[2]=="-I" && nf==6 && f[4]~/^[1-9][0-9]*$/ &&
                       f[5]=="-j" && (f[6] in owned)){
                        parent[f[6]]=c;position[c]=f[4]+0;hooks[f[6]]++;continue
                    }
                    bad=1
                }
                expected=(table=="filter"?2:1)
                for(c in owned){
                    chains++
                    if(owned[c]!=1 || total[c]<1 || hooks[c]!=1)bad=1
                }
                if(chains!=expected)bad=1
            }
            $1=="-N" && ($2 in owned) {declared[$2]++;next}
            $1=="-A" {
                c=$2
                if(c in owned){
                    line=$0;sub(/^-A [^ ]+ /,"",line)
                    gsub(/RELATED,ESTABLISHED/,"ESTABLISHED,RELATED",line)
                    if(line!=want[c,++count[c]])bad=1
                }
                for(i=3;i<NF;i++)if(($i=="-j"||$i=="-g") && ($(i+1) in owned)){
                    target=$(i+1)
                    if($0!="-A " parent[target] " -j " target)bad=1
                    refs[target]++
                }
                if(c in position){
                    if(++pos[c]==position[c])first[c]=$0
                }
            }
            END{
                for(c in owned)if(declared[c]!=1||count[c]!=total[c]||refs[c]!=1||
                    first[parent[c]]!="-A " parent[c] " -j " c)bad=1
                exit bad
            }' || return 1
    done
}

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
    [ "${1:-}" = current ] || gf_l3_wan_active_load || return 1
    rules=$(gf_rules_read) || return 1
    routes=$(gf_table_read) || return 1
    gf_policy_precedence "$rules" &&
        gf_routing_refs_owned "$rules" &&
        gf_rule_matches "$(gf_rule_at "$rules" "$GF_RULE")" "$GF_RULE" "$GF_NET" &&
        gf_rule_matches "$(gf_rule_at "$rules" "$((GF_RULE+1))")" "$((GF_RULE+1))" "$GF_WAN_IP/32" &&
        gf_routing_table_inventory "$routes" full >/dev/null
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
    gf_route_via_wan 1.1.1.1 "$GF_GW" "" &&
    gf_route_via_wan 1.1.1.1 "$GF_WAN_IP" "" &&
    gf_route_via_wan 1.1.1.1 "$GF_POOL_START" "$GF_LAN"
}

# Verify fallback L3 gateway services.
# In dynamic DHCP mode, if lease is temporarily lost (deconfig), the LAN gateway
# (172.24.0.1), firewall isolation, udhcpc client, and dnsmasq remain valid
# while WAN upstream is down (no WAN IP, no WAN routes, no rule 10304).
# Calling gf_l3_verify strict (default) requires active WAN lease; calling
# gf_l3_verify_degraded permits temporary lease loss during active FAILOVER.
gf_l3_verify() {
    local dns_mode="${1:-full}"
    gf_l3_wan_active_load || return 1
    [ ! -e "$GF_RUN/wan.reconcile" ] || return 1
    gf_has_addr "$GF_LAN" "$GF_GW/24" &&
    gf_has_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX" && gf_legacy_verify &&
    [ "$(gf_forwarding_get)" = 1 ] &&
    gf_firewall_verify &&
    gf_routing_verify && gf_routing_paths_verify &&
    gf_dns_config_matches "$dns_mode" && gf_l3_dns_running
}

# A failed kernel read is unknown, never evidence of an empty interface.
gf_wan_ipv4_empty() {
    local addresses
    addresses=$(gf_ip -4 addr show dev "$GF_WAN") || return 1
    printf '%s\n' "$addresses" | awk '$1=="inet"{bad=1} END{exit bad}'
}

# A lease or even the WAN client may be absent while the isolated local
# gateway is still a valid source for failback. Verify the degraded kernel
# state, not a process or receipt that need not exist for safe return.
gf_wan_routing_degraded_verify() {
    local rules routes
    rules=$(gf_rules_read) || return 1
    routes=$(gf_table_read) || return 1
    gf_policy_precedence "$rules" &&
        gf_routing_refs_owned "$rules" &&
        gf_rule_matches "$(gf_rule_at "$rules" "$GF_RULE")" "$GF_RULE" "$GF_NET" &&
        [ -z "$(gf_rule_at "$rules" "$((GF_RULE+1))")" ] &&
        gf_routing_table_inventory "$routes" lan >/dev/null
}

# A lost lease and a stopped DHCP client have separate postconditions.
# Include every receipt and reject dangling links, not just live files.
gf_wan_lease_records_absent() {
    local name
    for name in wan.applied wan.received wan.lease wan.reconcile; do
        [ ! -e "$GF_RUN/$name" ] && [ ! -L "$GF_RUN/$name" ] || return 1
    done
}

gf_wan_client_records_absent() {
    local name
    for name in udhcpc.pid udhcpc.identity; do
        [ ! -e "$GF_RUN/$name" ] && [ ! -L "$GF_RUN/$name" ] || return 1
    done
    [ "$(gf_wan_queue_state)" = empty ]
}

gf_l3_verify_lease_lost() {
    local dns_mode="${1:-full}"
    [ "$GF_WAN_MODE" = dhcp ] || return 1
    gf_wan_lease_records_absent || return 1
    gf_wan_routing_degraded_verify || return 1
    gf_has_addr "$GF_LAN" "$GF_GW/24" && gf_legacy_verify &&
    [ "$(gf_forwarding_get)" = 1 ] &&
    gf_firewall_verify &&
    gf_dns_config_matches "$dns_mode" && gf_l3_dns_running &&
    gf_wan_ipv4_empty
}

gf_l3_addresses_services_off() {
    gf_no_addr "$GF_LAN" "$GF_GW/24" &&
    {
        if [ "$GF_WAN_MODE" = dhcp ]; then
            gf_wan_lease_records_absent &&
                gf_wan_client_records_absent &&
                gf_wan_ipv4_empty
        else
            gf_no_addr "$GF_WAN" "$GF_WAN_IP/$GF_WAN_PREFIX"
        fi
    } &&
    gf_legacy_off &&
    [ "$(gf_forwarding_get)" = 0 ] &&
    [ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ] &&
    gf_routing_off
}

gf_l3_off() {
    local filter nat
    gf_l3_addresses_services_off || return 1
    filter=$(gf_ipt -t filter -S) || return 1
    nat=$(gf_ipt -t nat -S) || return 1
    printf '%s\n' "$filter" | awk '
        $1=="-N" && ($2=="AX53GF_IN"||$2=="AX53GF_FWD") {bad=1}
        $1=="-A" {for(i=3;i<NF;i++) if(($i=="-j"||$i=="-g") && ($(i+1)=="AX53GF_IN"||$(i+1)=="AX53GF_FWD")) bad=1}
        END {exit bad}' || return 1
    printf '%s\n' "$nat" | awk '
        $1=="-N" && $2=="AX53GF_NAT" {bad=1}
        $1=="-A" {for(i=3;i<NF;i++) if(($i=="-j"||$i=="-g") && $(i+1)=="AX53GF_NAT") bad=1}
        END {exit bad}'
}

# Post-reboot fallback DHCP duplicate-IP protection:
# AX53 has no battery-backed RTC. Absence of ARP replies never proves expiration
# of leases held by suspended or temporarily disconnected clients; therefore the
# DHCP server pool MUST NOT be released until monotonic uptime reaches 360s
# (previous 5m leases guaranteed expired). L3 routing, NAT, firewall, and
# dns-only DNS may be restored immediately after boot while holding the pool.
gf_fallback_dhcp_wait_ready() {
    local clock="${1:-${GF_CLOCK_FILE:-/proc/uptime}}" elapsed
    [ -r "$clock" ] || return 1
    elapsed=$(awk 'NR==1&&$1~/^[0-9]+([.][0-9]+)?$/{sub(/[.].*/,"",$1);print $1;ok=1}END{exit !ok}' "$clock") || return 1
    case "$elapsed" in ''|*[!0-9]*) return 1;; esac
    [ "$elapsed" -ge 360 ]
}
