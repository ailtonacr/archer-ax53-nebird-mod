#!/bin/sh
# Operator-run AX53 diagnostic, streamed to ash -s over verified SSH.
# Never install in watchdog/transition code. Full scan is not an atomic snapshot.
# Only the read-only get command is generated. Keep kernel log; never reset/set.
set -eu
export PATH=/sbin:/usr/sbin:/bin:/usr/bin
export LC_ALL=C
[ "$#" -eq 0 ] || exit 2
expected=f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428
module=/lib/modules/4.4.60/qca-ssdk.ko
node=/proc/driver/rtl8367s/vlan
lock=/var/run/switch-set.lock
[ "$(sha256sum "$module" | awk '{print $1}')" = "$expected" ] || exit 1
[ -e "$node" ] && [ -f "$lock" ] && [ ! -L "$lock" ] || exit 1
printf 'vid\tmembers_hex\tuntag_hex\n'
v=1
while [ "$v" -le 4094 ]; do
    end=$((v+31))
    [ "$end" -le 4094 ] || end=4094
    (
        exec 9<>"$lock"
        flock -n -x 9 || exit 1
        id=$v
        while [ "$id" -le "$end" ]; do
            anchor=$(dmesg | tail -1)
            [ -n "$anchor" ] || exit 1
            printf 'get %s' "$id" > "$node"
            dmesg | tail -9 | awk -v anchor="$anchor" -v vid="$id" '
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
                NR==1 {if($0!=anchor)bad=1;next}
                {
                    if($0 !~ /^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/)bad=1
                    sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"")
                    if(NR==2){if($0!~/^mbr=[0-9a-fA-F]+$/)bad=1;m=substr($0,5)}
                    else if(NR==3){if($0!~/^untag=[0-9a-fA-F]+$/)bad=1;u=substr($0,7)}
                    else {split("fid_msti envlanpol ivl_en meteridx vbpen vbpri",n," ");if($0!~("^" n[NR-3] "=[0-9]+$"))bad=1}
                }
                END {
                    a=hex(m);b=hex(u)
                    if(bad||NR!=9||a<0||b<0||!subset(b,a))exit 1
                    printf "%d\t%s\t%s\n",vid,tolower(m),tolower(u)
                }' || exit 1
            id=$((id+1))
        done
    ) || { echo "scan failed in block $v..$end" >&2; exit 1; }
    v=$((end+1))
    # Yield the native lock between bounded batches. This creates a
    # time-distributed inventory, not a proof of simultaneous state.
    [ "$v" -gt 4094 ] || sleep 1
done
