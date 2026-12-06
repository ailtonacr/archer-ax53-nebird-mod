# Parse one correlated printk response, not a hardware qualification.
# Grammar from TP-Link GPL-derived extphysw.c, SHA256 43a789826ce78f4da13887e1b67c69b9e6388af7ba57f0967b5b03889f8e5eff.
function number(s, i,c,n) {
    if(s~/^0x[0-9a-fA-F]+$/ && length(s)<=10){
        n=0
        for(i=3;i<=length(s);i++){c=index("0123456789abcdef",tolower(substr(s,i,1)))-1;n=16*n+c}
        return n
    }
    if(s~/^(0|[1-9][0-9]*)$/ && length(s)<=10 && s+0<=4294967295)return s+0
    return -1
}
# mbr/untag are always hexadecimal masks. The real AX53 stock printk uses
# bare hex (%x); the extphysw reference source prints 0x-prefixed hex. A
# bare value must never be reinterpreted as decimal (e.g. 10 means 0x10).
function hexnum(s, i,c,n) {
    if(s~/^0x[0-9a-fA-F]+$/)s=substr(s,3)
    else if(s!~/^[0-9a-fA-F]+$/)return -1
    if(length(s)>8)return -1
    n=0
    for(i=1;i<=length(s);i++){c=index("0123456789abcdef",tolower(substr(s,i,1)))-1;if(c<0)return -1;n=16*n+c}
    return n
}
function hexfield(s,key, v) {
    if(index(s,key "=")!=1){bad=1;return -1}
    v=hexnum(substr(s,length(key)+2))
    if(v<0)bad=1
    return v
}
function field(s,key, v) {
    if(index(s,key "=")!=1){bad=1;return -1}
    v=number(substr(s,length(key)+2))
    if(v<0)bad=1
    return v
}
function subset(a,b,i) {
    for(i=0;i<32;i++)if(int(a/2^i)%2 && !(int(b/2^i)%2))return 0
    return 1
}
BEGIN{
    split("mbr untag fid_msti envlanpol ivl_en meteridx vbpen vbpri",keys," ")
    if(kind=="vlan"){if(id!~/^[1-9][0-9]*$/||id+0>4094)bad=1}
    else if(kind~/^(pvid|ptype|isolation)$/){if(id!~/^(0|1|2|3|4|16)$/)bad=1}
    else bad=1
}
{
    # Only strip the optional kernel priority/timestamp prefix.
    sub(/^<[0-7]>/,"")
    sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"")
    if(kind=="vlan"){
        if(NF!=1 || NR>8){bad=1;next}
        if(NR<=2){
            if($0!~/^[a-z]+=(0x)?[0-9a-fA-F]+$/)bad=1
            value[NR]=hexfield($1,keys[NR])
        }else{
            if($0!~/^[a-z_]+=[0-9]+$/)bad=1
            value[NR]=field($1,keys[NR])
        }
    }else if(kind=="pvid"){
        if(NR!=1 || NF!=2 || $1!~/^pvid=[0-9]+$/ || $2!~/^priority=[0-9]+$/)bad=1
        pvid=field($1,"pvid");prio=field($2,"priority")
        if(pvid<1||pvid>4094||prio<0||prio>7)bad=1
    }else if(kind=="ptype"){
        if(NR!=1 || NF!=1 || $1!~/^type=[0-9]+$/)bad=1
        type=field($1,"type")
        # Numeric enum kept raw: do not presume enum ABI or ingress state.
        if(type<0||type>2)bad=1
    }else if(kind=="isolation"){
        if(NR!=1||NF!=2||$1!~/^portid:[0-9]+,$/||$2!~/^port_mask:0x[0-9a-fA-F]+$/){bad=1;next}
        actual=$1;sub(/^portid:/,"",actual);sub(/,$/,"",actual)
        if(number(actual)!=id+0)bad=1
        mask=number(substr($2,11));if(mask<0)bad=1
    }
}
END{
    if(kind=="vlan"){
        if(NR!=8||value[1]<0||value[2]<0||!subset(value[2],value[1]))bad=1
        for(i=3;i<=8;i++)if(value[i]<0||value[i]>65535)bad=1
    }else if(NR!=1)bad=1
    if(bad)exit 1
    if(kind=="vlan")printf "vlan %d member=%.0f untag=%.0f\n",id,value[1],value[2]
    else if(kind=="pvid")printf "pvid %d vid=%d priority=%d\n",id,pvid,prio
    else if(kind=="ptype")printf "ptype %d raw=%d\n",id,type
    else printf "isolation %d mask=%.0f\n",id,mask
}
