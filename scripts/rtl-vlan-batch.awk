# Strict batch decoder for the observed stock VLAN getter. Diagnostic only.
# The replies do not contain a VID: ordering depends on serialized getters.
FILENAME==ARGV[1] { before[++nb]=$0; next }
{ after[++na]=$0 }
function hex(s,i,n,d) {
    if(s !~ /^[0-9a-fA-F]+$/ || length(s)>8)return -1
    n=0;s=tolower(s)
    for(i=1;i<=length(s);i++){d=index("0123456789abcdef",substr(s,i,1))-1;n=n*16+d}
    return n
}
function subset(a,b) {
    while(a>0){if(a%2>=1 && b%2<1)return 0;a=int(a/2);b=int(b/2)}
    return 1
}
function strip_ts(s) {
    if(s!~/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/)return ""
    sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"",s)
    return s
}
function check_anchor(expected_lines, i) {
    if(nb<1||na<1)return 0
    for(i=1;i<=nb;i++)if(before[i]==before[nb])previous++
    for(i=1;i<=na;i++)if(after[i]==before[nb]){anchor=i;hits++}
    if(previous!=1||hits!=1||anchor>nb||na-anchor!=expected_lines)return 0
    for(i=1;i<=anchor;i++)if(after[i]!=before[nb-anchor+i])return 0
    return 1
}
function parse_vid_row(base, vid, j, s, m, u, a, b, fields) {
    split("fid_msti envlanpol ivl_en meteridx vbpen vbpri",fields," ")
    for(j=1;j<=8;j++){
        s=strip_ts(after[base+j])
        if(s=="")return ""
        if(j==1){if(s!~/^mbr=[0-9a-fA-F]+$/)return "";m=substr(s,5)}
        else if(j==2){if(s!~/^untag=[0-9a-fA-F]+$/)return "";u=substr(s,7)}
        else if(s!~("^" fields[j-2] "=[0-9]+$"))return ""
    }
    a=hex(m);b=hex(u)
    if(a<0||b<0||!subset(b,a))return ""
    return sprintf("%d\t%s\t%s",vid,tolower(m),tolower(u))
}
END {
    if(op_control!=""){
        if(op_control!~/^[1-9][0-9]*$/ || length(op_control)>4 || op_control<6 || op_control>4093)exit 1
        if(!check_anchor(72))exit 1
        vids[1]=1;vids[2]=2;vids[3]=3;vids[4]=4;vids[5]=5;vids[6]=op_control+0;vids[7]=4094
        for(vi=1;vi<=7;vi++){
            row=parse_vid_row(anchor+8*(vi-1),vids[vi])
            if(row=="")exit 1
            op_out[vi]=row
        }
        ports[1]=0;ports[2]=1;ports[3]=2;ports[4]=3;ports[5]=4;ports[6]=16;ports[7]=17
        for(pi=1;pi<=7;pi++){
            base=anchor+56+2*(pi-1)
            pv=strip_ts(after[base+1]);pt=strip_ts(after[base+2])
            if(pv!~/^pvid=[0-9]+ priority=[0-9]+$/ || pt!~/^type=[012]$/)exit 1
            split(pv,p,/[^0-9]+/)
            if(p[2]<1||p[2]>4094||p[3]<0||p[3]>7)exit 1
            port_out[pi]=sprintf("port\t%s\t%d\t%d\t%s",ports[pi],p[2]+0,p[3]+0,substr(pt,6))
        }
        ir=strip_ts(after[anchor+71]);ac=strip_ts(after[anchor+72])
        if(ir!~/^get asic reg addr 7[aA]9 value [0-9a-fA-F]+$/)exit 1
        if(ac!~/^get asic reg addr 7[aA][aA] value [0-9a-fA-F]+$/)exit 1
        n=split(ir,ip_f," ");iraw=hex(ip_f[n]);if(iraw<0||iraw>65535)exit 1
        n=split(ac,ac_f," ");araw=hex(ac_f[n]);if(araw<0||araw>65535)exit 1
        print "vid\tmembers_hex\tuntag_hex"
        for(vi=1;vi<=7;vi++)print op_out[vi]
        for(pi=1;pi<=7;pi++)print port_out[pi]
        printf "ingress\t%.0f\n",iraw
        printf "accept\t%.0f\n",araw
        exit 0
    }
    if(first!~/^[1-9][0-9]*$/ || last!~/^[1-9][0-9]*$/ ||
       first>last || last>4094 || last-first>=32)exit 1
    if(!check_anchor(8*(last-first+1)))exit 1
    for(vid=first;vid<=last;vid++){
        row=parse_vid_row(anchor+8*(vid-first),vid)
        if(row=="")exit 1
        rows[vid]=row
    }
    # Emit nothing unless the complete batch was accepted.
    for(vid=first;vid<=last;vid++)print rows[vid]
}
