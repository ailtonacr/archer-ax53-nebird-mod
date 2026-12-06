#!/bin/sh
# Read-only candidate performance experiment; NOT an authoritative readback.
# Requires local recovery access and a quiet laboratory. A complete scan
# holds the native lock, so never run this from the live watchdog or hotplug.
set -eu
export PATH=/sbin:/usr/sbin:/bin:/usr/bin
export LC_ALL=C
umask 077
[ "$#" -eq 2 ] && [ "$1" = --confirmed-local-lab ] || exit 2
parser=$2
[ -f "$parser" ] && [ ! -L "$parser" ] || exit 2
module=/lib/modules/4.4.60/qca-ssdk.ko
node=/proc/driver/rtl8367s/vlan
lock=/var/run/switch-set.lock
expected=f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428
actual=$(sha256sum "$module") || exit 1
[ "${actual%% *}" = "$expected" ] || exit 1
[ -e "$node" ] && [ -f "$lock" ] && [ ! -L "$lock" ] || exit 1
tmp=$(mktemp -d /tmp/ax53-batch-read.XXXXXX) || exit 1
trap 'rm -f "$tmp/before" "$tmp/after" "$tmp/first" "$tmp/second"; rmdir "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
uptime_seconds() { awk 'NR==1 && $1~/^[0-9]+\.[0-9]+$/{print $1;ok=1}END{exit !ok}' /proc/uptime; }
scan() {
    local v=1 end id
    printf 'vid\tmembers_hex\tuntag_hex\n'
    while [ "$v" -le 4094 ]; do
        end=$((v+31)); [ "$end" -le 4094 ] || end=4094
        dmesg > "$tmp/before" || return 1
        id=$v
        while [ "$id" -le "$end" ]; do
            printf 'get %s' "$id" > "$node" || return 1
            id=$((id+1))
        done
        dmesg > "$tmp/after" || return 1
        awk -v first="$v" -v last="$end" -f "$parser" "$tmp/before" "$tmp/after" || return 1
        v=$((end+1))
    done
}
exec 9<>"$lock"
flock -n -x 9 || exit 1
start=$(uptime_seconds) || exit 1
scan > "$tmp/first" || { echo 'first batch scan rejected' >&2; exit 1; }
middle=$(uptime_seconds) || exit 1
scan > "$tmp/second" || { echo 'second batch scan rejected' >&2; exit 1; }
end=$(uptime_seconds) || exit 1
cmp -s "$tmp/first" "$tmp/second" || { echo 'inventory changed between scans' >&2; exit 1; }
[ "$(wc -l < "$tmp/second")" -eq 4095 ] || exit 1
awk -v start="$start" -v middle="$middle" -v end="$end" 'BEGIN{if(middle<start||end<middle)exit 1;printf "scan1_seconds=%.2f\nscan2_seconds=%.2f\ntotal_seconds=%.2f\nqualification=INCOMPLETE\n",middle-start,end-middle,end-start}' >&2 || exit 1
cat "$tmp/second"
