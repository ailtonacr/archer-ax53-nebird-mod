# Dedicated primary-gateway probes. The main table is never changed.
# Remove the probe resources before claiming the gateway; restore only
# after releasing its address. Fallback rules 10303/10304 also precede them.
# Only the AX53 management address and two exact destinations are selected.
GF_PROBE_TABLE=204
GF_PROBE_RULE1=10305
GF_PROBE_RULE2=10306
gf_probe_routes_read() {
    local output
    if output=$(LC_ALL=C gf_ip -4 route show table "$GF_PROBE_TABLE" 2>&1); then
        printf '%s\n' "$output"
    else
        case "$output" in
            'Error: ipv4: FIB table does not exist.'|'Error: ipv4: FIB table does not exist.
Dump terminated') return 0;;
            *) return 1;;
        esac
    fi
}
gf_probe_rules_check() {
    local rules
    rules=$(gf_rules_read) || return 1
    printf '%s\n' "$rules" | awk -v mode="$1" -v r1="$GF_PROBE_RULE1" -v r2="$GF_PROBE_RULE2" -v table="$GF_PROBE_TABLE" '
        NF==0 {next}
        $1!~/^[0-9]+:$/ {bad=1;next}
        {
            p=$1;sub(/:$/,"",p);p+=0
            if(p==r1 || p==r2){
                target=(p==r1?"1.1.1.1":"8.8.8.8")
                src=$3;dst=$5;sub(/\/32$/,"",src);sub(/\/32$/,"",dst)
                if(NF!=7||$2!="from"||src!="172.24.0.2"||$4!="to"||dst!=target||$6!="lookup"||$7!=table||seen[p]++)bad=1
            } else {
                for(i=2;i<NF;i++)if(($i=="lookup"||$i=="table")&&$(i+1)==table)bad=1
            }
        }
        END{
            if(mode=="full"&&(!seen[r1]||!seen[r2]))bad=1
            if(mode=="empty"&&(seen[r1]||seen[r2]))bad=1
            if(mode!="full"&&mode!="empty"&&mode!="partial")bad=1
            exit bad
        }'
}
gf_probe_routes_check() {
    local routes
    routes=$(gf_probe_routes_read) || return 1
    printf '%s\n' "$routes" | awk -v mode="$1" '
        NF==0 {next}
        {dst=$1;sub(/\/32$/,"",dst)}
        NF!=5 || (dst!="1.1.1.1"&&dst!="8.8.8.8") || $2!="via" || $3!="172.24.0.1" || $4!="dev" || $5!="br-lan" || seen[dst]++ {bad=1}
        END{
            if(mode=="full"&&(!seen["1.1.1.1"]||!seen["8.8.8.8"]))bad=1
            if(mode=="empty"&&(seen["1.1.1.1"]||seen["8.8.8.8"]))bad=1
            if(mode!="full"&&mode!="empty"&&mode!="partial")bad=1
            exit bad
        }'
}
gf_probe_available() { gf_probe_rules_check empty && gf_probe_routes_check empty; }
gf_probe_verify() { gf_probe_rules_check full && gf_probe_routes_check full; }
gf_probe_partial_owned() { gf_probe_rules_check partial && gf_probe_routes_check partial; }
gf_probe_install() {
    gf_probe_available || return 1
    gf_ip -4 route add 1.1.1.1/32 via 172.24.0.1 dev br-lan table "$GF_PROBE_TABLE" &&
    gf_ip -4 route add 8.8.8.8/32 via 172.24.0.1 dev br-lan table "$GF_PROBE_TABLE" &&
    gf_ip -4 rule add priority "$GF_PROBE_RULE1" from 172.24.0.2/32 to 1.1.1.1/32 lookup "$GF_PROBE_TABLE" &&
    gf_ip -4 rule add priority "$GF_PROBE_RULE2" from 172.24.0.2/32 to 8.8.8.8/32 lookup "$GF_PROBE_TABLE" &&
    gf_probe_verify
}
gf_probe_remove_rule() {
    local priority="$1" target="$2" rules
    rules=$(gf_rules_read) || return 1
    if printf '%s\n' "$rules" | awk -v p="$priority:" '$1==p{found=1}END{exit !found}'; then
        gf_ip -4 rule del priority "$priority" from 172.24.0.2/32 to "$target/32" lookup "$GF_PROBE_TABLE" || return 1
    fi
}
gf_probe_remove_route() {
    local target="$1" routes
    routes=$(gf_probe_routes_read) || return 1
    if printf '%s\n' "$routes" | awk -v dst="$target" '{v=$1;sub(/\/32$/,"",v);if(v==dst)found=1}END{exit !found}'; then
        gf_ip -4 route del "$target/32" via 172.24.0.1 dev br-lan table "$GF_PROBE_TABLE" || return 1
    fi
}
gf_probe_remove() {
    # Never flush a table or remove a rule with unverified ownership.
    gf_probe_partial_owned &&
    gf_probe_remove_rule "$GF_PROBE_RULE1" 1.1.1.1 &&
    gf_probe_remove_rule "$GF_PROBE_RULE2" 8.8.8.8 &&
    gf_probe_remove_route 1.1.1.1 &&
    gf_probe_remove_route 8.8.8.8 &&
    gf_probe_available
}

gf_probe_restore() {
    # Recover only exact owned partial state while the primary is fenced.
    gf_probe_verify && return 0
    gf_probe_remove && gf_probe_install
}
