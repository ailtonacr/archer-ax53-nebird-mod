#!/bin/sh
# Read-only candidate performance experiment; NOT an authoritative readback.
# Requires local recovery access and a quiet laboratory. A complete scan
# holds the native lock, so never run this from the live watchdog or hotplug.
set -eu
export PATH=/sbin:/usr/sbin:/bin:/usr/bin
export LC_ALL=C
umask 077
[ "$#" -eq 2 ] || [ "$#" -eq 6 ] || [ "$#" -eq 7 ] || exit 2
# The scoped collector is observational only; the production wrapper
# obtains exclusive writer authority separately. Full audit stays lab-only.
case "$1:$#:${3:-}" in
    --confirmed-local-lab:*) ;;
    --scoped-observation:7:--operational-layout) ;;
    *) exit 2;;
esac
parser=$2
[ -f "$parser" ] && [ ! -L "$parser" ] || exit 2
full=0
scope=full
if [ "$#" -ge 6 ]; then
    case "$3:$#" in
        --full-layout:6) ;;
        --operational-layout:7)
            scope=operational
            control=$7
            case "$control" in ''|0*|*[!0-9]*) exit 2;; esac
            [ "${#control}" -le 4 ] && [ "$control" -ge 6 ] && [ "$control" -le 4093 ] || exit 2;;
        *) exit 2;;
    esac
    port_parser=$4 snapshot_parser=$5 deadline=$6
    for file in "$port_parser" "$snapshot_parser"; do
        [ -f "$file" ] && [ ! -L "$file" ] || exit 2
    done
    case "$deadline" in ""|0*|*[!0-9]*) exit 2;; esac
    [ "${#deadline}" -le 3 ] && [ "$deadline" -le 300 ] || exit 2
    if [ "$scope" = operational ]; then [ "$deadline" -le 10 ] || exit 2; fi
    full=1
fi
module=/lib/modules/4.4.60/qca-ssdk.ko
node=/proc/driver/rtl8367s/vlan
lock=/var/run/switch-set.lock
expected=f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428
abi_cache="${GF_RUN_ROOT:-/var/run}/ax53-abi.verified"
boot_now=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "")
if [ -n "$boot_now" ] && [ -f "$abi_cache" ] && [ ! -L "$abi_cache" ] &&
    [ "$(cat "$abi_cache" 2>/dev/null || echo "")" = "$boot_now" ]; then
    :
else
    actual=$(sha256sum "$module") || exit 1
    [ "${actual%% *}" = "$expected" ] || exit 1
    if [ -n "$boot_now" ] && [ -d "${GF_RUN_ROOT:-/var/run}" ] && [ ! -L "$abi_cache" ]; then
        printf '%s\n' "$boot_now" > "$abi_cache.tmp.$$" 2>/dev/null &&
            mv "$abi_cache.tmp.$$" "$abi_cache" 2>/dev/null || rm -f "$abi_cache.tmp.$$" 2>/dev/null || :
    fi
fi
[ -e "$node" ] && [ -f "$lock" ] && [ ! -L "$lock" ] || exit 1
if [ "$full" = 1 ]; then
    [ -e /proc/driver/rtl8367s/port ] && [ -e /proc/driver/rtl8367s/reg ] || exit 1
fi
tmp=$(mktemp -d /tmp/ax53-batch-read.XXXXXX) || exit 1
trap 'rm -f "$tmp/before" "$tmp/after" "$tmp/first" "$tmp/second" "$tmp/layout"; rmdir "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
uptime_seconds() { awk 'NR==1 && $1~/^[0-9]+\.[0-9]+$/{print $1;ok=1}END{exit !ok}' /proc/uptime; }
within_budget() {
    [ "$full" = 1 ] || return 0
    awk -v start="$start" -v limit="$deadline" '
        NR==1 && $1~/^[0-9]+\.[0-9]+$/ { ok=($1>=start && ($1-start)<limit); exit !ok }
        END { if (NR<1) exit 1 }' /proc/uptime
}
# Only the already documented read-only getter grammar is permitted.
# One correlated response per port/register, no guessed or derived register writes.
query_port() {
    local kind="$1" index="$2" path command
    case "$kind:$index" in
        pvid:0|pvid:1|pvid:2|pvid:3|pvid:4|pvid:16|pvid:17|ptype:0|ptype:1|ptype:2|ptype:3|ptype:4|ptype:16|ptype:17)
            path=/proc/driver/rtl8367s/port; command="$kind get $index";;
        ingress:0x07a9|accept:0x07aa)
            path=/proc/driver/rtl8367s/reg; command="get reg $index";;
        *) return 1;;
    esac
    within_budget && dmesg > "$tmp/before" || return 1
    printf '%s' "$command" > "$path" || return 1
    dmesg > "$tmp/after" || return 1
    awk -v kind="$kind" -f "$port_parser" "$tmp/before" "$tmp/after"
}
scan_batch() {
    local first="$1" last="$2" id
    within_budget || return 1
    dmesg > "$tmp/before" || return 1
    id=$first
    while [ "$id" -le "$last" ]; do
        printf 'get %s' "$id" > "$node" || return 1
        id=$((id+1))
    done
    dmesg > "$tmp/after" || return 1
    awk -v first="$first" -v last="$last" -f "$parser" "$tmp/before" "$tmp/after"
}
scan() {
    local v=1 end port pvid ptype value
    printf 'vid\tmembers_hex\tuntag_hex\n'
    if [ "$scope" = operational ]; then
        # Exactly seven known VIDs; never infer values of omitted entries.
        scan_batch 1 5 && scan_batch "$control" "$control" && scan_batch 4094 4094 || return 1
    else
        while [ "$v" -le 4094 ]; do
            end=$((v+31)); [ "$end" -le 4094 ] || end=4094
            scan_batch "$v" "$end" || return 1
            v=$((end+1))
        done
    fi
    if [ "$full" = 1 ]; then
        for port in 0 1 2 3 4 16 17; do
            pvid=$(query_port pvid "$port") || return 1
            ptype=$(query_port ptype "$port") || return 1
            printf 'port\t%s\t%s\t%s\t%s\n' "$port" "${pvid%|*}" "${pvid#*|}" "$ptype"
        done
        value=$(query_port ingress 0x07a9) || return 1
        printf 'ingress\t%s\n' "$value"
        value=$(query_port accept 0x07aa) || return 1
        printf 'accept\t%s\n' "$value"
        within_budget || return 1
    fi
}
exec 9<>"$lock"
flock -n -x 9 || exit 1
start=$(uptime_seconds) || exit 1
scan > "$tmp/first" || { echo 'first batch scan rejected' >&2; exit 1; }
middle=$(uptime_seconds) || exit 1
scan > "$tmp/second" || { echo 'second batch scan rejected' >&2; exit 1; }
end=$(uptime_seconds) || exit 1
cmp -s "$tmp/first" "$tmp/second" || { echo 'inventory changed between scans' >&2; exit 1; }
if [ "$full" = 1 ]; then
    within_budget || exit 1
    if [ "$scope" = operational ]; then
        [ "$(wc -l < "$tmp/second")" -eq 17 ] || exit 1
        awk -v scope=operational -v classify=1 -v control="$control" -f "$snapshot_parser" "$tmp/second" > "$tmp/layout" || exit 1
    else
        [ "$(wc -l < "$tmp/second")" -eq 4104 ] || exit 1
        awk -f "$snapshot_parser" "$tmp/second" > "$tmp/layout" || exit 1
    fi
    within_budget || exit 1
else
    [ "$(wc -l < "$tmp/second")" -eq 4095 ] || exit 1
fi
awk -v start="$start" -v middle="$middle" -v end="$end" 'BEGIN{if(middle<start||end<middle)exit 1;printf "scan1_seconds=%.2f\nscan2_seconds=%.2f\ntotal_seconds=%.2f\nqualification=INCOMPLETE\n",middle-start,end-middle,end-start}' >&2 || exit 1
if [ "$full" = 1 ]; then
    printf '%s\n' "scope=$scope" 'layout_mapping=SDK_CANDIDATE' 'writer_exclusivity=UNPROVEN' >&2
    # Preserve all raw observations including priority and register words.
    # The validated canonical layout can be regenerated offline.
    cat "$tmp/second"
else
    cat "$tmp/second"
fi
