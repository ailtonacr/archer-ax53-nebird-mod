# Data-only board control profile. A dedicated /30 must be reserved independently.
# Accepts optional ABI identity for backwards compatibility.
# Control-network addresses define transport scope, not cryptographic identity.
GF_CONTROL_VID=""
GF_CONTROL_IF=""
GF_CONTROL_IP=""
GF_PEER_IP=""
GF_FIRMWARE_HASH=""
GF_BOARD_ABI=""
gf_control_load() {
    local row
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    [ "$(wc -c < "$1")" -le 4096 ] || return 1
    row=$(awk -F= '
        function ipv4(s,a,n,i) {
            n=split(s,a,"."); if(n!=4)return 0
            for(i=1;i<=4;i++)if(a[i]!~/^(0|[1-9][0-9]?[0-9]?)$/ || a[i]+0>255)return 0
            return 1
        }
        function private(s,a) {
            split(s,a,".")
            return (a[1]==172 && a[2]>=16 && a[2]<=23) ||
                (a[1]==192 && a[2]==168 && a[3]!=0 && a[3]!=10)
        }
        /^#/ || /^$/ {next}
        NF!=2 || $1 !~ /^(control_vid|control_ip|peer_ip|firmware_sha256|board_abi)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2}
        END {
            if(bad || v["control_vid"]!~/^[1-9][0-9]?[0-9]?[0-9]?$/ ||
                v["control_vid"]+0>4093 || v["control_vid"]+0<=5 ||
                !ipv4(v["control_ip"]) || !ipv4(v["peer_ip"]) ||
                !private(v["control_ip"]) || !private(v["peer_ip"]) ||
                v["control_ip"]==v["peer_ip"] ||
                (seen["firmware_sha256"]+seen["board_abi"]>1) ||
                (seen["firmware_sha256"] && (v["firmware_sha256"]!~/^[a-f0-9]+$/ || length(v["firmware_sha256"])!=64)) ||
                (seen["board_abi"] && v["board_abi"]!="ax53-v1-rtl8367s-1"))exit 1
            split(v["control_ip"],a,".");split(v["peer_ip"],b,".")
            if(a[1]!=b[1] || a[2]!=b[2] || a[3]!=b[3] ||
                int(a[4]/4)!=int(b[4]/4) || a[4]%4<1 || a[4]%4>2 ||
                b[4]%4<1 || b[4]%4>2)exit 1
            tag="ax53-v1-rtl8367s-1"
            if(seen["firmware_sha256"]) tag=v["firmware_sha256"]
            else if(seen["board_abi"]) tag=v["board_abi"]
            print v["control_vid"],v["control_ip"],v["peer_ip"],tag
        }' "$1") || return 1
    set -- $row
    [ "$#" -eq 4 ] || return 1
    GF_CONTROL_VID=$1 GF_CONTROL_IP=$2 GF_PEER_IP=$3 GF_FIRMWARE_HASH= GF_BOARD_ABI=
    case "$4" in ax53-v1-rtl8367s-1) GF_BOARD_ABI=$4;; *) GF_FIRMWARE_HASH=$4;; esac
    GF_CONTROL_IF="eth1.$GF_CONTROL_VID"
}
gf_build17_pool_profile_valid() {
    [ "${GF_PRIMARY_POOL_START:-}" = 172.24.0.100 ] &&
        [ "${GF_PRIMARY_POOL_END:-}" = 172.24.0.249 ] &&
        [ "${GF_POOL_START:-}" = 172.24.0.60 ] &&
        [ "${GF_POOL_END:-}" = 172.24.0.89 ]
}
