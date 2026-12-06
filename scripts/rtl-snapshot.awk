# Convert a complete raw diagnostic capture using the SDK candidate map.
# Never emits a qualification token; comparison and provenance are separate.
function hex(s,i,n,d) {
    if(s!~/^[0-9a-fA-F]+$/||length(s)>8)return -1
    n=0;s=tolower(s)
    for(i=1;i<=length(s);i++){d=index("0123456789abcdef",substr(s,i,1))-1;n=n*16+d}
    return n
}
function bit(n,b){return int(n/2^b)%2}
function subset(a,b,i){for(i=0;i<32;i++)if(bit(a,i)&&!bit(b,i))return 0;return 1}
BEGIN {
    FS="\t"
    split("0 1 2 3 4 16 17",order," ")
    for(i=1;i<=7;i++){p=order[i];physical[p]=(p<16?p:p-10)}
    names[0]="all";names[1]="tagged";names[2]="untagged"
}
NR==1 {if($0!="vid\tmembers_hex\tuntag_hex")bad=1;next}
NR<=4095 {
    v=NR-1;m=hex($2);u=hex($3)
    if(NF!=3||$1!=sprintf("%d",v)||$1!~/^[1-9][0-9]*$/||
        m<0||u<0||!subset(m,196639)||!subset(u,m))bad=1
    member[v]=m;untag[v]=u
    next
}
NR>=4096 && NR<=4102 {
    p=order[NR-4095]
    if(NF!=5||$1!="port"||$2!~/^(0|1|2|3|4|16|17)$/||$2!=p||$3!~/^[1-9][0-9]*$/||
        $3>4094||$4!~/^[0-7]$/||$5!~/^[012]$/)bad=1
    pvid[p]=$3;ptype[p]=$5
    next
}
NR==4103||NR==4104 {
    if(NF!=2||$2!~/^(0|[1-9][0-9]*)$/||$2>65535)bad=1
    if(NR==4103){if($1!="ingress")bad=1;ingress=$2}
    else {if($1!="accept")bad=1;accept=$2}
    next
}
{bad=1}
END {
    if(NR!=4104||ingress>2047)bad=1
    for(i=1;i<=7;i++){
        p=order[i];b=physical[p]
        if(int(accept/2^(2*b))%4!=ptype[p])bad=1
    }
    if(bad)exit 1
    print "VID MEMBER UNTAG"
    for(v=1;v<=4094;v++)printf "%d %.0f %.0f\n",v,member[v],untag[v]
    print "PORT PVID INGRESS ACCEPT"
    for(i=1;i<=7;i++){
        p=order[i];printf "%d %d %d %s\n",p,pvid[p],bit(ingress,physical[p]),names[ptype[p]]
    }
}
