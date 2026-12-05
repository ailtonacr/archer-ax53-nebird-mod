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
                if(position[c]==1 && $0=="-A " c " -j AX53GF_" (c=="INPUT"?"IN":"FWD"))offset[c]=1
                if($0 in want){
                    seen[$0]++
                    # Candidate fallback chains can precede the control hook;
                    # other stock accepts may not.
                    if(position[c]-offset[c]>(c=="INPUT"?1:2))bad=1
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
gf_control_addresses_verify() {
    local v4 v6
    v4=$(gf_ip -4 addr show dev "$GF_CONTROL_IF") || return 1
    printf '%s\n' "$v4" | awk -v addr="$GF_CONTROL_IP/30" '
        $1=="inet"{n++;if($2!=addr)bad=1}END{exit !(n==1&&!bad)}' || return 1
    v6=$(gf_ip -6 addr show dev "$GF_CONTROL_IF") || return 1
    printf '%s\n' "$v6" | awk '$1=="inet6"{bad=1}END{exit bad}'
}
