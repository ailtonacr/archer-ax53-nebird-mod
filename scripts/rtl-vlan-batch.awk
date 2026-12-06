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
END {
    if(first!~/^[1-9][0-9]*$/ || last!~/^[1-9][0-9]*$/ ||
       first>last || last>4094 || last-first>=32 || nb<1 || na<1)exit 1
    for(i=1;i<=nb;i++)if(before[i]==before[nb])previous++
    for(i=1;i<=na;i++)if(after[i]==before[nb]){anchor=i;hits++}
    if(previous!=1||hits!=1||anchor>nb||na-anchor!=8*(last-first+1))exit 1
    for(i=1;i<=anchor;i++)if(after[i]!=before[nb-anchor+i])exit 1
    split("fid_msti envlanpol ivl_en meteridx vbpen vbpri",fields," ")
    for(vid=first;vid<=last;vid++){
        for(j=1;j<=8;j++){
            s=after[anchor+8*(vid-first)+j]
            if(s!~/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/)exit 1
            sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"",s)
            if(j==1){if(s!~/^mbr=[0-9a-fA-F]+$/)exit 1;m=substr(s,5)}
            else if(j==2){if(s!~/^untag=[0-9a-fA-F]+$/)exit 1;u=substr(s,7)}
            else if(s!~("^" fields[j-2] "=[0-9]+$"))exit 1
        }
        a=hex(m);b=hex(u)
        if(a<0||b<0||!subset(b,a))exit 1
        rows[vid]=sprintf("%d\t%s\t%s",vid,tolower(m),tolower(u))
    }
    # Emit nothing unless the complete batch was accepted.
    for(vid=first;vid<=last;vid++)print rows[vid]
}
