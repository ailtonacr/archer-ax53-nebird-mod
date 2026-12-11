#!/bin/sh
# Read-only target evidence, usable on Build17 via SSH stdin.
# No module changes, debugfs mounts, offload policy writes or packet injection.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
samples=1
if [ "$#" -ne 0 ]; then
    [ "$#" -eq 2 ] && [ "$1" = --samples ] || exit 2
    samples="$2"
fi
case "$samples" in ''|*[!0-9]*|0*) exit 2;; esac
[ "${#samples}" -le 2 ] && [ "$samples" -le 60 ] || exit 2
printf 'kernel=%s\n' "$(uname -r)"
grep -E '^(build|git_commit|git_tree)=' /etc/managed-switch-build
printf 'boot_id=%s\n' "$(cat /proc/sys/kernel/random/boot_id)"
if [ -r /tp_data/gateway-failover/offload-boot.conf ]; then
    case "$(cat /tp_data/gateway-failover/offload-boot.conf)" in
        mode=software-only) echo offload_boot=software-only;;
        *) echo offload_boot=unknown;;
    esac
else
    echo offload_boot=stock-or-unknown
fi
printf 'journal='
cat /tp_data/gateway-failover/journal
echo '=== modules (name, refcount, holders) ==='
awk '$1~/^(ecm|ecm_ovs|shortcut_fe|shortcut_fe_cm|shortcut_fe_ipv6|shortcut_fe_drv|fast_classifier|qca_nss.*|nf_sc|sfe|ppe_drv)$/{print $1,$3,$4}' /proc/modules
echo '=== frontend parameter ==='
if [ -r /sys/module/ecm/parameters/front_end_selection ]; then
    cat /sys/module/ecm/parameters/front_end_selection
else
    echo unavailable
fi
echo '=== debugfs mount ==='
awk '$2=="/sys/kernel/debug" && $3=="debugfs"{print $2,$3}' /proc/mounts
echo '=== stock module hashes ==='
for file in /lib/modules/4.4.60/ecm.ko /lib/modules/iplatform/shortcut-fe.ko /lib/modules/iplatform/shortcut-fe-ipv6.ko /lib/modules/iplatform/shortcut-fe-cm.ko; do
    [ ! -f "$file" ] || sha256sum "$file"
done
base=/sys/kernel/debug/ecm
if [ -d "$base" ]; then
    echo ecm_debugfs=present
    for af in ipv4 ipv6; do
        for engine in nss sfe; do
            if [ -d "$base/ecm_$engine"_"$af" ]; then
                printf 'frontend.%s.%s=present\n' "$engine" "$af"
            else
                printf 'frontend.%s.%s=absent\n' "$engine" "$af"
            fi
        done
    done
    if [ -f "$base/ecm_db/defunct_all" ] && [ ! -L "$base/ecm_db/defunct_all" ] && [ -w "$base/ecm_db/defunct_all" ]; then
        echo defunct_all=writable
    else
        echo defunct_all=unverified
    fi
    for f in front_end_ipv4_stop front_end_ipv6_stop ecm_nss_ipv4/accelerated_count ecm_nss_ipv4/pending_accel_count ecm_nss_ipv4/pending_decel_count ecm_nss_ipv4/register_L3_hook ecm_nss_ipv4/vlan_passthrough_set ecm_nss_ipv6/accelerated_count ecm_nss_ipv6/pending_accel_count ecm_nss_ipv6/pending_decel_count ecm_nss_ipv6/register_L3_hook ecm_nss_ipv6/vlan_passthrough_set; do
        if [ -f "$base/$f" ] && [ -r "$base/$f" ]; then
            v=$(cat "$base/$f") || v=unreadable
            case "$v" in ''|*[!0-9]*) v=invalid;; esac
            printf '%s=%s\n' "$f" "$v"
        else
            printf '%s=absent\n' "$f"
        fi
    done
else
    echo ecm_debugfs=absent
fi
if [ -r /proc/sys/dev/nss/general/redirect ]; then
    printf 'nss_redirect='
    cat /proc/sys/dev/nss/general/redirect
fi
# Read only native conntrack statistics (never dump or delete flows).
echo '=== conntrack version ==='
if command -v conntrack >/dev/null 2>&1; then conntrack -V 2>/dev/null || :; fi
for node in speed duplex carrier; do
    file="/sys/class/net/eth1/$node"
    value=$(cat "$file" 2>/dev/null) || value=unavailable
    printf 'eth1.%s=%s\n' "$node" "$value"
done
# Raw snapshots retain monotonic timestamps and cumulative native counters.
# A client-side speed test can run concurrently; no traffic generated here.
i=0
while [ "$i" -lt "$samples" ]; do
    i=$((i+1))
    printf '=== sample=%s uptime=' "$i"
    cat /proc/uptime
    printf 'sample_boot_id=%s\n' "$(cat /proc/sys/kernel/random/boot_id)"
    printf 'journal='
    cat /tp_data/gateway-failover/journal
    echo '=== per-CPU snapshot ==='
    awk '/^cpu[0-9]+ /{print}' /proc/stat
    echo '=== networking softirq snapshot ==='
    grep -E 'NET_RX:|NET_TX:' /proc/softirqs || :
    echo '=== ECM sample ==='
    if [ -d "$base" ]; then
        echo sample_ecm=present
        for f in front_end_ipv4_stop front_end_ipv6_stop ecm_nss_ipv4/accelerated_count ecm_nss_ipv4/pending_accel_count ecm_nss_ipv4/pending_decel_count ecm_nss_ipv6/accelerated_count ecm_nss_ipv6/pending_accel_count ecm_nss_ipv6/pending_decel_count; do
            v=$(cat "$base/$f" 2>/dev/null) || v=unavailable
            case "$v" in ''|*[!0-9]*) v=unavailable;; esac
            printf 'sample_ecm.%s=%s\n' "$f" "$v"
        done
    else
        echo sample_ecm=absent
    fi
    echo '=== connection tracking counters ==='
    for node in nf_conntrack_count nf_conntrack_max; do
        value=$(cat "/proc/sys/net/netfilter/$node" 2>/dev/null) || value=unavailable
        case "$value" in ''|*[!0-9]*) value=unavailable;; esac
        printf '%s=%s\n' "$node" "$value"
    done
    if command -v conntrack >/dev/null 2>&1; then
        conntrack -S 2>/dev/null || echo conntrack_stats=unavailable
    fi
    echo '=== interface counters ==='
    awk '$1~/^(br-lan|eth1|eth1\.4094|eth1\.2|eth1\.99):$/{print}' /proc/net/dev
    [ "$i" -eq "$samples" ] || sleep 1
done
