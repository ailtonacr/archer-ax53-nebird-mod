# A fresh getter response must follow a unique, unchanged kernel-log anchor.
# dmesg may discard its oldest lines; permit only a matching overlap.
FILENAME==ARGV[1] { before[++nb]=$0; next }
{ after[++na]=$0 }
function hex(s, i,n,d) {
    if (s !~ /^[0-9a-fA-F]+$/ || length(s)>8) return -1
    n=0; s=tolower(s)
    for(i=1;i<=length(s);i++){d=index("0123456789abcdef",substr(s,i,1))-1;n=n*16+d}
    return n
}
function subset(a,b) {
    while(a>0){if(a%2>=1 && b%2<1)return 0;a=int(a/2);b=int(b/2)}
    return 1
}
function strip(s) {
    if(s !~ /^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/) return ""
    sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"",s)
    return s
}
END {
    if(nb<1 || na<1)exit 1
    for(i=1;i<=nb;i++)if(before[i]==before[nb])nprev++
    for(i=1;i<=na;i++)if(after[i]==before[nb]){anchor=i;nhit++}
    if(nprev!=1 || nhit!=1 || anchor>nb)exit 1
    for(i=1;i<=anchor;i++)if(after[i]!=before[nb-anchor+i])exit 1
    expected=(kind=="vlan"?8:1)
    if(na-anchor!=expected)exit 1
    for(i=1;i<=expected;i++){v[i]=strip(after[anchor+i]);if(v[i]=="")exit 1}
    if(kind=="vlan"){
        if(v[1]!~/^mbr=[0-9a-fA-F]+$/ || v[2]!~/^untag=[0-9a-fA-F]+$/)exit 1
        m=hex(substr(v[1],5)); u=hex(substr(v[2],7))
        if(m<0 || u<0 || !subset(u,m))exit 1
        # Stock prints additional fields which can contain unstable values.
        # Check the framing only, never claim those fields are valid.
        split("fid_msti envlanpol ivl_en meteridx vbpen vbpri",names," ")
        for(i=1;i<=6;i++)if(v[i+2]!~("^" names[i] "=[0-9]+$"))exit 1
        printf "%.0f|%.0f\n",m,u
    } else if(kind=="pvid"){
        if(v[1]!~/^pvid=[0-9]+ priority=[0-9]+$/)exit 1
        split(v[1],p,/[^0-9]+/)
        if(p[2]<1||p[2]>4094||p[3]<0||p[3]>7)exit 1
        printf "%d|%d\n",p[2],p[3]
    } else if(kind=="ingress" || kind=="accept"){
        if(kind=="ingress" && v[1]!~/^get asic reg addr 7[aA]9 value [0-9a-fA-F]+$/)exit 1
        if(kind=="accept" && v[1]!~/^get asic reg addr 7[aA][aA] value [0-9a-fA-F]+$/)exit 1
        n=split(v[1],p," "); raw=hex(p[n])
        if(raw<0 || raw>65535)exit 1
        printf "%.0f\n",raw
    } else if(kind=="ptype"){
        if(v[1]!~/^type=[012]$/)exit 1
        print substr(v[1],6)
    } else exit 1
}
