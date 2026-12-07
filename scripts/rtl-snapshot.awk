# Convert a full audit or exact seven-VID operational candidate capture.
# Operational scope requires a valid control VID and classification only.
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
    if(scope==""||scope=="full")nv=4094
    else if(scope=="operational"){
        if(classify!=1||control!~/^[1-9][0-9]*$/||control+0<6||control+0>4093)bad=1
        nv=7
        split("1 2 3 4 5 " control " 4094",vid_order," ")
    }else bad=1
    if(nv==4094)for(i=1;i<=nv;i++)vid_order[i]=i

}
NR==1 {if($0!="vid\tmembers_hex\tuntag_hex")bad=1;next}
NR<=nv+1 {
    v=vid_order[NR-1];m=hex($2);u=hex($3)
    if(NF!=3||$1!=sprintf("%d",v)||$1!~/^[1-9][0-9]*$/||
        m<0||u<0||!subset(m,196639)||!subset(u,m))bad=1
    member[v]=m;untag[v]=u
    next
}
NR>=nv+2 && NR<=nv+8 {
    p=order[NR-nv-1]
    if(NF!=5||$1!="port"||$2!~/^(0|1|2|3|4|16|17)$/||$2!=p||$3!~/^[1-9][0-9]*$/||
        $3>4094||$4!~/^[0-7]$/||$5!~/^[012]$/)bad=1
    pvid[p]=$3;priority[p]=$4;ptype[p]=$5
    next
}
NR==nv+9||NR==nv+10 {
    if(NF!=2||$2!~/^(0|[1-9][0-9]*)$/||$2>65535)bad=1
    if(NR==nv+9){if($1!="ingress")bad=1;ingress=$2}
    else {if($1!="accept")bad=1;accept=$2}
    next
}
{bad=1}
# Exact raw classification. Unlike the canonical display, this preserves
# PVID priority and both complete register words. This is a comparison of
# observations, NOT an assertion about acquisition atomicity or traffic.
function matches(mode, v,m,u,p,pv,pt,stock,control_on,tagged,wan,lan,j) {
    if(mode=="reset"){
        if(ingress!=223||accept!=0)return 0
        for(j=1;j<=nv;j++){
            v=vid_order[j];m=0;u=0
            if(v==1){m=196639;u=196639}
            if(member[v]!=m||untag[v]!=u)return 0
        }
        for(p in physical){
            if(pvid[p]!=1||priority[p]!=0||ptype[p]!=0)return 0
        }
        return 1
    }
    stock=(mode=="stock")
    tagged=(mode!="stock"&&mode!="vid1-cleared")
    control_on=(mode!="stock"&&mode!="vid1-cleared"&&mode!="vid1-tagged"&&mode!="unarmed")
    if(ingress!=223||accept!=(tagged?4100:4096))return 0
    wan=3;lan=65566
    if(mode=="wan-fenced"||mode=="lan-fenced"||mode=="fenced")wan=1
    if(mode=="fallback")wan=65537
    if(mode=="lan-fenced"||mode=="fenced"||mode=="fallback"||mode=="wan-test"||mode=="wan-test-pvid")lan=65564
    for(j=1;j<=nv;j++){
        v=vid_order[j];m=0;u=0
        if(v==1&&stock){m=196639;u=196639}
        if(v==2){m=lan;u=28}
        if(v==4094){m=wan;u=1}
        if(v==control&&control_on){m=65538;u=0}
        if(member[v]!=m||untag[v]!=u)return 0
    }
    for(p in physical){
        pv=(p==0?4094:(p==16||p==17?1:2))
        if(p==1&&(mode=="fenced"||mode=="fallback"||mode=="wan-test"))pv=control
        pt=(p==16||(p==1&&tagged)?1:0)
        if(pvid[p]!=pv||priority[p]!=0||ptype[p]!=pt)return 0
    }
    return 1
}
END {
    if(NR!=nv+10||ingress>2047)bad=1
    for(i=1;i<=7;i++){
        p=order[i];b=physical[p]
        if(int(accept/2^(2*b))%4!=ptype[p])bad=1
    }
    if(bad)exit 1
    if(classify==1){
        if(control!~/^[1-9][0-9]*$/||control+0<6||control+0>4093)exit 1
        # vid1-tagged and unarmed describe the identical hardware state.
        # Use a single canonical state; callers may not infer intent from it.
        n=split("reset stock vid1-cleared vid1-tagged primary wan-fenced lan-fenced fenced fallback wan-test wan-test-pvid",states," ")
        for(i=1;i<=n;i++)if(matches(states[i])){found=states[i];count++}
        if(count!=1)exit 1
        print found
        exit 0
    }
    print "VID MEMBER UNTAG"
    for(v=1;v<=4094;v++)printf "%d %.0f %.0f\n",v,member[v],untag[v]
    print "PORT PVID INGRESS ACCEPT"
    for(i=1;i<=7;i++){
        p=order[i];printf "%d %d %d %s\n",p,pvid[p],bit(ingress,physical[p]),names[ptype[p]]
    }
}
