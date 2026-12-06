# Strict complete-table schema; not an assertion that stock exports this format.
function number(s, i,c,n) {
    if(s~/^0[xX][0-9a-fA-F]+$/){
        n=0;for(i=3;i<=length(s);i++){c=index("0123456789abcdef",tolower(substr(s,i,1)))-1;n=16*n+c}
        return n
    }
    if(s~/^(0|[1-9][0-9]*)$/)return s+0
    return -1
}
function bit(n,b) {return int(n/(2^b))%2}
function subset(a,b, i) {for(i=0;i<=16;i++)if(bit(a,i)&&!bit(b,i))return 0;return 1}
function want(v,m,u) {if(members[v]!=m || untag[v]!=u || !seen_vlan[v])bad=1}
BEGIN {
    allowed=65567
    ports["0"]=1;ports["1"]=1;ports["2"]=1;ports["3"]=1;ports["4"]=1;ports["16"]=1;ports["17"]=1
    # VID1 is residual stock, never a control VLAN. Port17 must be
    # observed, but no populated VLAN may include it in this candidate.
    if(control !~ /^[1-9][0-9]*$/ || control<3 || control>4093)bad=1
}
$0=="VID MEMBER UNTAG" || $0=="vid member untag" {if(vhdr++ || phdr)bad=1;next}
$0=="PORT PVID INGRESS ACCEPT" || $0=="port pvid ingress accept" {if(!vhdr || phdr++)bad=1;next}
/^[[:space:]]*$/ {next}
!phdr {
    if(!vhdr || NF!=3){bad=1;next}
    v=number($1);m=number($2);u=number($3)
    if(v<1||v>4094||m<0||m>allowed||u<0||u>allowed||!subset(m,allowed)||!subset(u,m)||seen_vlan[v]++){bad=1;next}
    members[v]=m;untag[v]=u
    if(v!=2 && v!=4094 && v!=control && m!=0)bad=1
    next
}
{
    if(NF!=4){bad=1;next}
    port=number($1);pv=number($2);ing=number($3);accept=$4
    if(!(port in ports)||pv<1||pv>4094||ing!=1||seen_port[port]++ || accept!~/^(all|tagged|untagged)$/){bad=1;next}
    pvid[port]=pv;type[port]=accept
}
END {
    if(!vhdr||!phdr)bad=1
    if(require_full)for(v=1;v<=4094;v++)if(!seen_vlan[v])bad=1
    for(port in ports)if(!seen_port[port])bad=1
    if(mode=="primary" || mode=="unarmed" || mode=="wan-test" || mode=="wan-test-pvid")want(4094,3,1)
    else if(mode=="fenced" || mode=="wan-fenced" || mode=="lan-fenced")want(4094,1,1)
    else if(mode=="fallback")want(4094,65537,1)
    else bad=1
    if(mode=="primary" || mode=="unarmed" || mode=="wan-fenced")want(2,65566,28)
    else want(2,65564,28)
    if(mode=="unarmed") {
        if(seen_vlan[control] && members[control]!=0)bad=1
    } else want(control,65538,0)
    if(pvid[0]!=4094 || type[16]!="tagged")bad=1
    if(pvid[17]!=1)bad=1
    # Port17 has no member bit in the allowed mask. It is not an
    # alternate CPU data path in the proposed qualified layout.
    for(port=2;port<=4;port++)if(pvid[port]!=2 || type[port]=="tagged")bad=1
    if(type[0]=="tagged")bad=1
    if(mode=="primary"||mode=="unarmed"||mode=="wan-fenced"||mode=="lan-fenced"||mode=="wan-test-pvid") {if(pvid[1]!=2)bad=1}
    else if(pvid[1]!=control)bad=1
    if(mode!="unarmed" && type[1]!="tagged")bad=1
    exit bad?1:0
}
