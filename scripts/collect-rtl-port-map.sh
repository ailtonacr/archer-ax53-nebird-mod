#!/bin/sh
# AX53 Build 2-compatible diagnostic. Run under an independently verified
# management session; it sends only fixed read queries, never set/reset/init.
# Do not run during a transition. Results are not a production authorization.
set -eu
export LC_ALL=C
export PATH=/sbin:/usr/sbin:/bin:/usr/bin
umask 077
[ "$#" -eq 0 ] || exit 2
module=/lib/modules/4.4.60/qca-ssdk.ko
driver=/proc/driver/rtl8367s
lock=/var/run/switch-set.lock
expected=f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428
actual=$(sha256sum "$module") || exit 1
[ "${actual%% *}" = "$expected" ] || exit 1
[ -e "$driver/port" ] && [ -e "$driver/reg" ] || exit 1
[ -f "$lock" ] && [ ! -L "$lock" ] || exit 1
exec 9<>"$lock"
flock -n -x 9 || exit 1
tmp=$(mktemp -d /tmp/ax53-port-map.XXXXXX) || exit 1
trap 'rm -f "$tmp/before" "$tmp/after" "$tmp/first" "$tmp/second"; rmdir "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
query() {
    local kind="$1" id="$2" node command
    case "$kind:$id" in
        ptype:0|ptype:1|ptype:2|ptype:3|ptype:4|ptype:16|ptype:17) node=port; command="ptype get $id";;
        reg:07a9|reg:07aa) node=reg; command="get reg 0x$id";;
        *) return 1;;
    esac
    dmesg > "$tmp/before" || return 1
    printf '%s' "$command" > "$driver/$node" || return 1
    dmesg > "$tmp/after" || return 1
    awk -v kind="$kind" -v id="$id" '
        FILENAME==ARGV[1]{before[++nb]=$0;next}
        {after[++na]=$0}
        END{
            if(nb<1 || na<2)exit 1
            for(i=1;i<=nb;i++)if(before[i]==before[nb])prev++
            for(i=1;i<=na;i++)if(after[i]==before[nb]){anchor=i;hits++}
            if(prev!=1||hits!=1||anchor>nb||na-anchor!=1)exit 1
            for(i=1;i<=anchor;i++)if(after[i]!=before[nb-anchor+i])exit 1
            s=after[na]
            if(s!~/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/)exit 1
            sub(/^\[[[:space:]]*[0-9]+\.[0-9]+\][[:space:]]*/,"",s)
            if(kind=="ptype"){
                if(s!~/^type=[012]$/)exit 1
                printf "ptype\t%s\t%s\n",id,substr(s,6)
            }else if(kind=="reg"){
                if(tolower(s)!~("^get asic reg addr " substr(id,2) " value [0-9a-f]+$"))exit 1
                raw=tolower(s);sub(/^.* value /,"",raw)
                if(length(raw)<1||length(raw)>4)exit 1
                printf "reg\t%s\t%s\n",id,raw
            }else exit 1
        }' "$tmp/before" "$tmp/after"
}
scan() {
    local p
    printf '%s\n' ax53-port-crosscheck-v1
    for p in 0 1 2 3 4 16 17; do query ptype "$p" || return 1; done
    query reg 07a9 && query reg 07aa
}
scan > "$tmp/first" || exit 1
scan > "$tmp/second" || exit 1
cmp -s "$tmp/first" "$tmp/second" || exit 1
cat "$tmp/second"
