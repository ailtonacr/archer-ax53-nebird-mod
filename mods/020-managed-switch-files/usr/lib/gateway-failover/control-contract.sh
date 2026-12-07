# Read-only control-link verification. The same declarative contract is
# emitted for commissioning; no production VLAN or address is allocated.
gf_control_manifest() {
    printf '%s\n' "control_vid=$GF_CONTROL_VID" "member_mask=65538" "untag_mask=0"         "interface=$GF_CONTROL_IF" "address=$GF_CONTROL_IP/30" "peer=$GF_PEER_IP"         "parent=eth1" "bridge=none" "ipv6=disabled" "forwarding=deny"
    printf '%s\n' "input_chain=AX53CTRL_IN" "forward_chain=AX53CTRL_FWD"
}
gf_control_firewall_verify() {
    local listing
    listing=$(gf_ipt -t filter -S) || return 1
    printf '%s\n' "$listing" | awk -v peer="$GF_PEER_IP/32" -v dev="$GF_CONTROL_IF" '
        BEGIN{
            expected["AX53CTRL_IN",1]="-A AX53CTRL_IN -s " peer " -m state --state ESTABLISHED,RELATED -j ACCEPT"
            expected["AX53CTRL_IN",2]="-A AX53CTRL_IN -j DROP"
            expected["AX53CTRL_FWD",1]="-A AX53CTRL_FWD -j DROP"
            want["-A INPUT -i " dev " -j AX53CTRL_IN"]=1
            want["-A FORWARD -i " dev " -j AX53CTRL_FWD"]=1
            want["-A FORWARD -o " dev " -j AX53CTRL_FWD"]=1
        }
        $1=="-N" && ($2=="AX53CTRL_IN"||$2=="AX53CTRL_FWD"){declared[$2]++}
        $1=="-A" {
            c=$2
            if(c=="AX53CTRL_IN"||c=="AX53CTRL_FWD"){
                line=$0;gsub(/RELATED,ESTABLISHED/,"ESTABLISHED,RELATED",line)
                if(line!=expected[c,++count[c]])bad=1
            }
            if(c=="INPUT"||c=="FORWARD"){
                position[c]++
                if($0 in want){
                    seen[$0]++
                    # Isolation MUST precede every fallback/vendor chain,
                    # including while that other chain is being recovered.
                    if(position[c]>(c=="INPUT"?1:2))bad=1
                }
            }
            for(i=3;i<NF;i++)if(($i=="-j"||$i=="-g")&&($(i+1)=="AX53CTRL_IN"||$(i+1)=="AX53CTRL_FWD")){
                if(!($0 in want))bad=1
            }
        }
        END{
            for(rule in want)if(seen[rule]!=1)bad=1
            exit !(declared["AX53CTRL_IN"]==1&&declared["AX53CTRL_FWD"]==1&&
                count["AX53CTRL_IN"]==2&&count["AX53CTRL_FWD"]==1&&!bad)
        }'
}
# Linux VLAN inventory is independent of the switch ASIC table. Reject an
# existing VID under any alias/parent, and require an exact unique owned row
# when verifying or removing the dedicated control interface.
gf_control_vlan_inventory() {
    local mode="$1" file="${2:-/proc/net/vlan/config}"
    case "$mode" in absent|present) ;; *) return 1;; esac
    [ -r "$file" ] || return 1
    awk -F'|' -v mode="$mode" -v vid="$GF_CONTROL_VID" -v dev="$GF_CONTROL_IF" '
        function trim(s){sub(/^[[:space:]]+/,"",s);sub(/[[:space:]]+$/,"",s);return s}
        function name(s){return length(s)<=15 && s~/^[A-Za-z0-9_.-]+$/}
        NR==1 {if(NF!=2||trim($1)!="VLAN Dev name"||trim($2)!="VLAN ID")bad=1;next}
        NR==2 {if($0!="Name-Type: VLAN_NAME_TYPE_RAW_PLUS_VID_NO_PAD")bad=1;next}
        {
            if(NF!=3){bad=1;next}
            d=trim($1);v=trim($2);p=trim($3)
            if(!name(d)||!name(p)||v!~/^[1-9][0-9]*$/||v+0>4094||seen[d]++){bad=1;next}
            if(v==vid||d==dev){
                n++
                if(v!=vid||d!=dev||p!="eth1")bad=1
            }
        }
        END{exit !(NR>=2&&!bad&&((mode=="absent"&&n==0)||(mode=="present"&&n==1)))}' "$file"
}
gf_control_addresses_verify() {
    local v4 v6
    v4=$(gf_ip -4 addr show dev "$GF_CONTROL_IF") || return 1
    printf '%s\n' "$v4" | awk -v addr="$GF_CONTROL_IP/30" '
        $1=="inet"{n++;if($2!=addr)bad=1}END{exit !(n==1&&!bad)}' || return 1
    v6=$(gf_ip -6 addr show dev "$GF_CONTROL_IF") || return 1
    printf '%s\n' "$v6" | awk '$1=="inet6"{bad=1}END{exit bad}'
}

# Linux-side lifecycle; caller owns the network lock, durable control
# intent and verified physical primary layout. No switch-register writes.
gf_control_chains_absent() {
    gf_chain_absent filter AX53CTRL_IN && gf_chain_absent filter AX53CTRL_FWD
}
gf_control_install_firewall() {
    gf_control_chains_absent &&
    gf_ipt -N AX53CTRL_IN &&
    gf_ipt -N AX53CTRL_FWD &&
    gf_ipt -A AX53CTRL_IN -s "$GF_PEER_IP/32" -m state --state ESTABLISHED,RELATED -j ACCEPT &&
    gf_ipt -A AX53CTRL_IN -j DROP &&
    gf_ipt -A AX53CTRL_FWD -j DROP &&
    gf_ipt -I INPUT 1 -i "$GF_CONTROL_IF" -j AX53CTRL_IN &&
    gf_ipt -I FORWARD 1 -o "$GF_CONTROL_IF" -j AX53CTRL_FWD &&
    gf_ipt -I FORWARD 1 -i "$GF_CONTROL_IF" -j AX53CTRL_FWD &&
    gf_control_firewall_verify
}
gf_control_remove_firewall() {
    # Only a fully verified set may be removed. Caller already detached
    # the Linux interface; the physical VLAN remains separately qualified.
    gf_control_firewall_verify &&
    gf_ipt -D INPUT -i "$GF_CONTROL_IF" -j AX53CTRL_IN &&
    gf_ipt -D FORWARD -i "$GF_CONTROL_IF" -j AX53CTRL_FWD &&
    gf_ipt -D FORWARD -o "$GF_CONTROL_IF" -j AX53CTRL_FWD &&
    gf_remove_chain filter INPUT AX53CTRL_IN &&
    gf_remove_chain filter FORWARD AX53CTRL_FWD &&
    gf_control_chains_absent
}
gf_control_route_available() {
    local routes
    routes=$(gf_ip -4 route show table all) || return 1
    printf '%s\n' "$routes" | awk -v address="$GF_CONTROL_IP" '
        function n(s,a){split(s,a,".");return (((a[1]*256+a[2])*256+a[3])*256+a[4])}
        BEGIN{addr=n(address)}
        $1=="default" {next}
        {
            dest=$1
            if($1 ~ /^(local|broadcast|unreachable|blackhole|prohibit|throw)$/)dest=$2
            if(dest=="default")next
            if(dest !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/){bad=1;next}
            split(dest,a,"/");p=(a[2]==""?32:a[2]+0)
            if(p<0||p>32){bad=1;next}
            # Detect any overlapping route, including a host route for peer.
            q=(p>30?30:p)
            if(int(addr/(2^(32-q)))==int(n(a[1])/(2^(32-q))))bad=1
        }
        END{exit bad}'
}

gf_control_partial_owned() {
    local listing
    listing=$(gf_ipt -t filter -S) || return 1
    printf '%s\n' "$listing" | awk -v peer="$GF_PEER_IP/32" -v dev="$GF_CONTROL_IF" '
        BEGIN {
            allowed["-N AX53CTRL_IN"]=1;allowed["-N AX53CTRL_FWD"]=1
            allowed["-A AX53CTRL_IN -s " peer " -m state --state ESTABLISHED,RELATED -j ACCEPT"]=1
            allowed["-A AX53CTRL_IN -j DROP"]=1
            allowed["-A AX53CTRL_FWD -j DROP"]=1
            allowed["-A INPUT -i " dev " -j AX53CTRL_IN"]=1
            allowed["-A FORWARD -i " dev " -j AX53CTRL_FWD"]=1
            allowed["-A FORWARD -o " dev " -j AX53CTRL_FWD"]=1
        }
        /AX53CTRL_/ {
            line=$0;gsub(/RELATED,ESTABLISHED/,"ESTABLISHED,RELATED",line)
            if(!allowed[line]||seen[line]++)bad=1
        }
        END{exit bad}'
}
gf_control_remove_partial() {
    local listing
    gf_control_partial_owned || return 1
    listing=$(gf_ipt -t filter -S) || return 1
    if printf '%s\n' "$listing" | awk -v needle="-A INPUT -i $GF_CONTROL_IF -j AX53CTRL_IN" '$0==needle {found=1} END{exit !found}' ; then
        gf_ipt -D INPUT -i "$GF_CONTROL_IF" -j AX53CTRL_IN || return 1
    fi
    for direction in -i -o; do
        if printf '%s\n' "$listing" | awk -v needle="-A FORWARD $direction $GF_CONTROL_IF -j AX53CTRL_FWD" '$0==needle {found=1} END{exit !found}' ; then
            gf_ipt -D FORWARD "$direction" "$GF_CONTROL_IF" -j AX53CTRL_FWD || return 1
        fi
    done
    gf_remove_chain filter INPUT AX53CTRL_IN &&
        gf_remove_chain filter FORWARD AX53CTRL_FWD && gf_control_chains_absent
}
