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
# One owned resource plan is shared by admission, inspection and reconciliation.
# The source, next hop and interface are intentionally not configurable here.
gf_probe_plan() {
    printf '%s %s\n' "$GF_PROBE_RULE1" 1.1.1.1 "$GF_PROBE_RULE2" 8.8.8.8
}
gf_probe_rules_snapshot() {
    local rules plan
    rules=$(gf_rules_read) || return 1
    plan=$(gf_probe_plan) || return 1
    printf '%s\n' "$rules" | LC_ALL=C awk -v plan="$plan" -v table="$GF_PROBE_TABLE" '
        BEGIN {
            n=split(plan, rows, "\n")
            for(i=1;i<=n;i++){split(rows[i],row," "); targets[row[1]]=row[2]; order[i]=row[1]}
        }
        NF==0 {next}
        $1!~/^[0-9]+:$/ {bad=1;next}
        {
            p=$1;sub(/:$/,"",p);p+=0
            if(p in targets){
                src=$3;dst=$5;sub(/\/32$/,"",src);sub(/\/32$/,"",dst)
                if(NF!=7||$2!="from"||src!="172.24.0.2"||$4!="to"||dst!=targets[p]||$6!="lookup"||$7!=table||seen[p]++)bad=1
            } else {
                for(i=2;i<NF;i++)if(($i=="lookup"||$i=="table")&&$(i+1)==table)bad=1
            }
        }
        END{
            if(bad)exit 1
            for(i=1;i<=n;i++)if(seen[order[i]])print order[i],targets[order[i]]
        }'
}
gf_probe_routes_snapshot() {
    local routes plan
    routes=$(gf_probe_routes_read) || return 1
    plan=$(gf_probe_plan) || return 1
    printf '%s\n' "$routes" | LC_ALL=C awk -v plan="$plan" '
        BEGIN {
            n=split(plan,rows,"\n")
            for(i=1;i<=n;i++){split(rows[i],row," "); targets[row[2]]=1; order[i]=row[2]}
        }
        NF==0 {next}
        {dst=$1;sub(/\/32$/,"",dst)}
        NF!=5 || !(dst in targets) || $2!="via" || $3!="172.24.0.1" || $4!="dev" || $5!="br-lan" || seen[dst]++ {bad=1}
        END{
            if(bad)exit 1
            for(i=1;i<=n;i++)if(seen[order[i]])print order[i]
        }'
}
gf_probe_rules_check() {
    local actual expected
    actual=$(gf_probe_rules_snapshot) || return 1
    case "$1" in
        empty) [ -z "$actual" ];;
        full) expected=$(gf_probe_plan) && [ "$actual" = "$expected" ];;
        partial) return 0;;
        *) return 1;;
    esac
}
gf_probe_routes_check() {
    local actual expected
    actual=$(gf_probe_routes_snapshot) || return 1
    case "$1" in
        empty) [ -z "$actual" ];;
        full) expected=$(gf_probe_plan | awk '{print $2}') && [ "$actual" = "$expected" ];;
        partial) return 0;;
        *) return 1;;
    esac
}
gf_probe_available() { gf_probe_rules_check empty && gf_probe_routes_check empty; }
gf_probe_verify() { gf_probe_rules_check full && gf_probe_routes_check full; }
gf_probe_partial_owned() { gf_probe_rules_check partial && gf_probe_routes_check partial; }
gf_probe_install() {
    local plan priority target
    gf_probe_available || return 1
    plan=$(gf_probe_plan) || return 1
    while IFS=' ' read -r priority target; do
        gf_ip -4 route add "$target/32" via 172.24.0.1 dev br-lan table "$GF_PROBE_TABLE" || return 1
    done <<EOF
$plan
EOF
    while IFS=' ' read -r priority target; do
        gf_ip -4 rule add priority "$priority" from 172.24.0.2/32 to "$target/32" lookup "$GF_PROBE_TABLE" || return 1
    done <<EOF
$plan
EOF
    gf_probe_verify
}
gf_probe_remove() {
    local rules routes priority target
    # Snapshot both resources before any removal. Unknown entries prevent
    # reconciliation; partial ownership is limited to the exact probe plan.
    rules=$(gf_probe_rules_snapshot) || return 1
    routes=$(gf_probe_routes_snapshot) || return 1
    if [ -n "$rules" ]; then
        while IFS=' ' read -r priority target; do
            gf_ip -4 rule del priority "$priority" from 172.24.0.2/32 to "$target/32" lookup "$GF_PROBE_TABLE" || return 1
        done <<EOF
$rules
EOF
    fi
    if [ -n "$routes" ]; then
        while IFS= read -r target; do
            gf_ip -4 route del "$target/32" via 172.24.0.1 dev br-lan table "$GF_PROBE_TABLE" || return 1
        done <<EOF
$routes
EOF
    fi
    gf_probe_available
}
gf_probe_restore() {
    # Recover only exact owned partial state while the primary is fenced.
    gf_probe_verify && return 0
    gf_probe_remove && gf_probe_install
}
