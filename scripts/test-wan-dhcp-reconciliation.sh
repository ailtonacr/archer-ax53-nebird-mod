#!/bin/bash
# Run the actual lease reconciler against a private kernel-state adapter.
# No interfaces, routing tables or daemons on the host are modified.
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$root/mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
GF_RUN="$tmp/run"
GF_CLOCK_FILE="$tmp/clock"
printf '1.00 2.00\n' > "$GF_CLOCK_FILE"
GF_CONTROL_IP=192.168.250.1
mkdir -p "$GF_RUN/dhcp-events"
cat > "$tmp/profile" <<'EOF'
wan_ip=dhcp
wan_prefix=dhcp
upstream_gateway=dhcp
primary_wan_observed=none
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
EOF
gf_l3_load "$tmp/profile"
printf '0: from all lookup local\n32766: from all lookup main\n32767: from all lookup default\n' > "$tmp/rules"
: > "$tmp/routes"; : > "$tmp/wan"
gf_l3_wan_dhcp_identity() { printf '111 222\n'; }
gf_l3_dns_running() { return 1; }
gf_ip() {
    local action="$*" entry file priority
    case "$action" in
        '-4 rule show') cat "$tmp/rules";;
        '-4 route show table 203') cat "$tmp/routes";;
        '-4 addr show dev eth1.4094') cat "$tmp/wan";;
        '-4 rule add priority '*)
            [ "${FAIL_RULE:-0}" = 0 ] || return 1
            priority=$5
            printf '%s: from %s lookup 203\n' "$priority" "$7" >> "$tmp/rules";;
        '-4 rule del priority '*)
            priority=$5
            awk -v p="$priority:" '$1!=p' "$tmp/rules" > "$tmp/next"
            mv "$tmp/next" "$tmp/rules";;
        '-4 route add '*)
            shift 3
            entry="$*"; entry=${entry% table 203}
            printf '%s\n' "$entry" >> "$tmp/routes";;
        '-4 route del '*)
            shift 3
            entry="$*"; entry=${entry% table 203}
            grep -Fxv "$entry" "$tmp/routes" > "$tmp/next" || :
            mv "$tmp/next" "$tmp/routes";;
        '-4 addr add '*)
            printf 'inet %s scope global eth1.4094\n' "$4" >> "$tmp/wan";;
        'addr del '*)
            grep -Fv "inet $3 " "$tmp/wan" > "$tmp/next" || :
            mv "$tmp/next" "$tmp/wan";;
        *) printf 'unexpected ip operation: %s\n' "$action" >&2; return 1;;
    esac
}
publish() {
    local seq="$1" event="$2" identity="$3" ip="${4:-}" gw="${5:-}"
    printf '%d\n' "$((10#$seq))" > "$GF_RUN/dhcp-events/.seq"
    cat > "$GF_RUN/dhcp-events/ev-$seq" <<EOF
seq=$seq
event=$event
client_identity=$identity
interface=eth1.4094
ip=$ip
subnet=255.255.255.0
router=$gw
dns=1.1.1.1
lease=${TEST_LEASE:-3600}
timestamp=${TEST_TIMESTAMP:-1}
EOF
}
assert_ip() {
    [ "$GF_WAN_IP" = "$1" ] && [ "$(wc -l < "$tmp/wan")" -eq 1 ]
    grep -Fq "inet $1/24 " "$tmp/wan"
    grep -Fxq "10304: from $1/32 lookup 203" "$tmp/rules"
    [ ! -e "$GF_RUN/wan.lease" ]
    [ ! -e "$GF_RUN/wan.reconcile" ]
}
# Same process and generation: bound, renewal, changed IP and gateway.
publish 00000001 bound '111 222' 192.168.0.32 192.168.0.1
gf_wan_process_events
assert_ip 192.168.0.32
publish 00000002 renew '111 222' 192.168.0.32 192.168.0.1
gf_wan_process_events
assert_ip 192.168.0.32
publish 00000003 renew '111 222' 192.168.0.77 192.168.0.2
gf_wan_process_events
assert_ip 192.168.0.77
grep -Fxq 'default via 192.168.0.2 dev eth1.4094' "$tmp/routes"
# A late callback, or a record with no provenance, must not mutate the kernel.
publish 00000004 deconfig '111 111'
publish 00000005 deconfig ''
publish 00000010 deconfig '111 222'
printf 'event=bound\n' >> "$GF_RUN/dhcp-events/ev-00000010"
publish 00000011 deconfig '111 222'
sed -i 's/^seq=00000011$/seq=00000001/' "$GF_RUN/dhcp-events/ev-00000011"
if gf_wan_process_events; then echo 'malformed event accepted' >&2; exit 1; fi
assert_ip 192.168.0.77
publish 00000006 leasefail '111 222'
gf_wan_process_events
[ ! -s "$tmp/wan" ] && [ "$(cat "$tmp/routes")" = '172.24.0.0/24 dev br-lan scope link' ]
[ ! -e "$GF_RUN/wan.applied" ] && [ ! -e "$GF_RUN/wan.lease" ]
gf_wan_routing_degraded_verify
printf 'default via 192.168.0.1 dev eth1.4094\n' >> "$tmp/routes"
if gf_wan_routing_degraded_verify; then echo 'stale WAN route accepted' >&2; exit 1; fi
sed -i '/^default /d' "$tmp/routes"
printf '10304: from 192.168.0.77/32 lookup 203\n' >> "$tmp/rules"
if gf_wan_routing_degraded_verify; then echo 'stale WAN source rule accepted' >&2; exit 1; fi
sed -i '/^10304:/d' "$tmp/rules"
gf_wan_routing_degraded_verify
publish 00000007 bound '111 222' 192.168.0.88 192.168.0.1
gf_wan_process_events
assert_ip 192.168.0.88
publish 00000012 nak '111 222'
gf_wan_process_events
[ ! -s "$tmp/wan" ] && [ ! -e "$GF_RUN/wan.applied" ]
publish 00000013 bound '111 222' 192.168.0.88 192.168.0.1
gf_wan_process_events
assert_ip 192.168.0.88
# On a mid-apply failure compensation must remove partial kernel state.
publish 00000014 renew '111 222' 192.168.0.89 192.168.0.1
FAIL_RULE=1
export FAIL_RULE
if gf_wan_process_events; then echo 'partial apply accepted' >&2; exit 1; fi
unset FAIL_RULE
[ ! -s "$tmp/wan" ] && [ "$(cat "$tmp/routes")" = '172.24.0.0/24 dev br-lan scope link' ]
[ ! -e "$GF_RUN/wan.applied" ]
# A torn receipt cannot fall back to an old mirror.
printf 'interrupted\n' > "$GF_RUN/wan.reconcile"
gf_wan_record_write "$GF_RUN/wan.lease" 192.168.0.88 24 192.168.0.1 "" 999999
if gf_wan_applied_load; then echo 'stale mirror accepted' >&2; exit 1; fi
rm -f "$GF_RUN/wan.reconcile" "$GF_RUN/wan.lease"
publish 00000016 bound '111 222' 192.168.0.90 192.168.0.1
gf_wan_process_events
assert_ip 192.168.0.90
# Failure to clear a reconcile marker cannot acknowledge the event or apply
# the following event over unfinished recovery evidence.
(
    gf_wan_reconcile_clear() { return 1; }
    publish 00000017 renew '111 222' 192.168.0.91 192.168.0.1
    publish 00000018 renew '111 222' 192.168.0.92 192.168.0.1
    if gf_wan_process_events; then echo 'failed marker cleanup accepted' >&2; exit 1; fi
    [ -f "$GF_RUN/wan.reconcile" ]
    [ -f "$GF_RUN/dhcp-events/ev-00000017" ]
    [ -f "$GF_RUN/dhcp-events/ev-00000018" ]
    grep -Fq 'inet 192.168.0.91/24 ' "$tmp/wan"
)
gf_wan_process_events
assert_ip 192.168.0.92
# Exercise the actual udhcpc publisher and actual consumer together. Only
# process identity and kernel I/O are adapted; the publisher's validation,
# sequencing, serialization and event format are unmodified.
stage="$tmp/stage"
export GF_WAN_FIXTURE_LIB="$root/mods/020-managed-switch-files/usr/lib/gateway-failover"
mkdir -p "$stage" "$tmp/data/gateway-failover" "$tmp/runroot"
cp "$root/mods/020-managed-switch-files/usr/lib/gateway-failover/wan-dhcp.script" "$stage/"
: > "$tmp/data/gateway-failover/platform.conf"
printf '1.00 2.00\n' > "$tmp/uptime"
cat > "$stage/process-lock.sh" <<'EOF'
gf_proc_parent() { printf '111\n'; }
gf_identity() { [ "$1" = 111 ] && printf '111 222\n'; }
EOF
cat > "$stage/control-profile.sh" <<'EOF'
gf_control_load() { GF_CONTROL_IP=192.168.250.1; }
EOF
cat > "$stage/platform-l3.sh" <<'EOF'
. "$GF_WAN_FIXTURE_LIB/platform-l3.sh"
gf_l3_load() { GF_WAN_MODE=dhcp GF_WAN=eth1.4094; }
gf_l3_wan_dhcp_identity() { printf '111 222\n'; }
EOF
GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/runroot" \
    GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
    ip=192.168.0.91 subnet=255.255.255.0 router=192.168.0.1 dns='1.1.1.1 8.8.8.8' lease=3600 \
    sh "$stage/wan-dhcp.script" renew
GF_RUN="$tmp/runroot/ax53-fallback"
gf_wan_process_events
assert_ip 192.168.0.91
cp "$GF_RUN/dhcp-events/.seq" "$tmp/seq.good"
printf 'bad\n' > "$GF_RUN/dhcp-events/.seq"
if GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/runroot" \
    GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
    sh "$stage/wan-dhcp.script" deconfig; then
    echo 'invalid generation counter accepted' >&2; exit 1
fi
[ -z "$(find "$GF_RUN/dhcp-events" -name 'ev-*' -print)" ]
rm "$GF_RUN/dhcp-events/.seq"
ln -s "$tmp/seq.good" "$GF_RUN/dhcp-events/.seq"
if GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/runroot" \
    GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
    sh "$stage/wan-dhcp.script" deconfig; then
    echo 'symlink generation counter accepted' >&2; exit 1
fi
rm "$GF_RUN/dhcp-events/.seq"
mv "$tmp/seq.good" "$GF_RUN/dhcp-events/.seq"
for n in 1 2; do
    GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/runroot" \
        GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
        ip=192.168.0.91 subnet=255.255.255.0 router=192.168.0.1 lease=3600 \
        sh "$stage/wan-dhcp.script" renew &
done
wait
[ -f "$GF_RUN/dhcp-events/ev-00000002" ]
[ -f "$GF_RUN/dhcp-events/ev-00000003" ]
gf_wan_process_events
assert_ip 192.168.0.91
cat > "$stage/process-lock.sh" <<'EOF'
gf_proc_parent() { printf '999\n'; }
gf_identity() { [ "$1" = 999 ] && printf '999 222\n'; }
EOF
GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/runroot" \
    GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
    sh "$stage/wan-dhcp.script" deconfig
[ -z "$(find "$GF_RUN/dhcp-events" -name 'ev-*' -print)" ]
assert_ip 192.168.0.91
echo 'OK: staged udhcpc publisher to real reconciler event integration'
echo 'OK: real lease reconciler with private kernel adapter: renew, address change, loss, delayed callback, partial failure and reacquire'


# Runtime supervision: no work on a healthy idle client; an absent client
# or torn application must be cleaned before a new acquisition starts.
(
    GF_RUN="$tmp/supervision"
    mkdir -p "$GF_RUN/dhcp-events"
    : > "$tmp/supervision.trace"
    gf_l3_wan_dhcp_identity() { [ -e "$GF_RUN/client" ] && printf '111 222\n'; }
    gf_l3_wan_dhcp_pid() { gf_l3_wan_dhcp_identity >/dev/null; }
    gf_l3_wan_dhcp_stop() {
        printf 'stop\n' >> "$tmp/supervision.trace"
        [ "${STOP_FAIL:-0}" = 0 ] || return 1
        rm -f "$GF_RUN/client"
    }
    gf_wan_deconfig_apply() {
        printf 'deconfig\n' >> "$tmp/supervision.trace"
        rm -f "$GF_RUN/wan.reconcile"
    }
    gf_l3_wan_dhcp_start() {
        printf 'start\n' >> "$tmp/supervision.trace"
        : > "$GF_RUN/client"
        rm -f "$GF_RUN/wan.reconcile"
        : > "$tmp/wan"
        printf '172.24.0.0/24 dev br-lan scope link\n' > "$tmp/routes"
        printf '0: from all lookup local\n32766: from all lookup main\n32767: from all lookup default\n' > "$tmp/rules"
        rm -f "$GF_RUN/wan.applied" "$GF_RUN/wan.received" "$GF_RUN/wan.lease" "$GF_RUN/wan.reconcile"
    }
    gf_ip() {
        case "$*" in
            '-4 rule show') printf '0: from all lookup local\n32766: from all lookup main\n32767: from all lookup default\n';;
            '-4 route show table 203') printf '172.24.0.0/24 dev br-lan scope link\n';;
            '-4 addr show dev eth1.4094') return 0;;
            *) printf 'unexpected ip operation: %s\n' "$*" >&2; return 1;;
        esac
    }
    gf_wan_process_events() { printf 'drain\n' >> "$tmp/supervision.trace"; }
    gf_wan_runtime_work_pending
    gf_wan_service_runtime
    [ "$(cat "$tmp/supervision.trace")" = "$(printf 'stop\ndeconfig\nstart\ndrain')" ]
    if gf_wan_runtime_work_pending; then exit 1; fi
    : > "$GF_RUN/wan.reconcile"
    rm -f "$GF_RUN/client"
    : > "$tmp/supervision.trace"
    gf_wan_runtime_work_pending
    STOP_FAIL=1
    if gf_wan_service_runtime; then exit 1; fi
    [ "$(cat "$tmp/supervision.trace")" = stop ]
    [ -e "$GF_RUN/wan.reconcile" ]
    STOP_FAIL=0
    : > "$tmp/supervision.trace"
    gf_wan_service_runtime
    [ "$(cat "$tmp/supervision.trace")" = "$(printf 'stop\ndeconfig\nstart\ndrain')" ]
)
# A live client with a lost callback must lose expired WAN state.
(
    GF_RUN="$tmp/expiry"
    mkdir -p "$GF_RUN/dhcp-events"
    gf_l3_wan_dhcp_pid() { return 0; }
    gf_l3_wan_dhcp_stop() { :; }
    gf_l3_wan_dhcp_start() { :; }
    TEST_LEASE=10 TEST_TIMESTAMP=1 publish 00000001 bound '111 222' 192.168.0.91 192.168.0.1
    gf_wan_process_events
    grep -Fxq 'expires_at=11' "$GF_RUN/wan.applied"
    printf '10.00 0.00\n' > "$GF_CLOCK_FILE"
    gf_wan_applied_load
    TEST_LEASE=10 TEST_TIMESTAMP=10 publish 00000002 renew '111 222' 192.168.0.91 192.168.0.1
    printf '11.00 0.00\n' > "$GF_CLOCK_FILE"
    gf_wan_service_runtime
    grep -Fxq 'expires_at=20' "$GF_RUN/wan.applied"
    printf '20.00 0.00\n' > "$GF_CLOCK_FILE"
    if gf_wan_applied_load; then exit 1; fi
    gf_wan_runtime_work_pending
    gf_wan_service_runtime
    [ ! -e "$GF_RUN/wan.applied" ]
    [ ! -s "$tmp/wan" ]
    gf_wan_routing_degraded_verify
    # Build13 used the same runtime path but had no expires_at. It is not
    # safe to adopt after upgrade/reboot; cleanup/reacquisition is required.
    cat > "$GF_RUN/wan.applied" <<'OLD'
wan_ip=192.168.0.91
wan_prefix=24
wan_net=192.168.0.0/24
upstream_gateway=192.168.0.1
dns=1.1.1.1
OLD
    if gf_wan_applied_load; then exit 1; fi
    [ -z "$GF_WAN_IP" ] && [ -z "$GF_UPSTREAM" ]
    gf_wan_runtime_work_pending
    gf_wan_service_runtime
    [ ! -e "$GF_RUN/wan.applied" ] && [ ! -s "$tmp/wan" ]
    cat > "$GF_RUN/wan.received" <<'OLD'
wan_ip=192.168.0.91
wan_prefix=24
wan_net=192.168.0.0/24
upstream_gateway=192.168.0.1
dns=1.1.1.1
OLD
    if gf_wan_received_load; then exit 1; fi
    TEST_LEASE=10 TEST_TIMESTAMP=1 publish 00000003 bound '111 222' 192.168.0.91 192.168.0.1
    if gf_wan_process_events; then exit 1; fi
    [ ! -e "$GF_RUN/wan.applied" ]
    if gf_wan_event_deadline 21 10 || gf_wan_event_deadline 20 0 ||
        gf_wan_event_deadline 20 4294967296; then exit 1; fi
    [ "$(gf_wan_event_deadline 20 4294967295)" = 4294967315 ]
    printf 'bad\n' > "$GF_CLOCK_FILE"
    if gf_wan_event_deadline 20 10; then exit 1; fi
)
printf '1.00 2.00\n' > "$GF_CLOCK_FILE"
# Read errors are not proof of absent IPv4.
(
    gf_ip() { return 2; }
    if gf_wan_ipv4_empty; then exit 1; fi
    gf_ip() { printf 'inet 192.168.0.32/24 scope global eth1.4094\n'; }
    if gf_wan_ipv4_empty; then exit 1; fi
    gf_ip() { return 0; }
    gf_wan_ipv4_empty
)
# Queue cleanup preserves the publisher flock inode across generations.
(
    GF_RUN="$tmp/reset-queue"
    mkdir -p "$GF_RUN/dhcp-events"
    : > "$GF_RUN/dhcp-events/.seq.lock"
    printf '1\n' > "$GF_RUN/dhcp-events/.seq"
    : > "$GF_RUN/dhcp-events/ev-00000001"
    before=$(stat -c %i "$GF_RUN/dhcp-events/.seq.lock")
    gf_wan_queue_reset
    [ "$(stat -c %i "$GF_RUN/dhcp-events/.seq.lock")" = "$before" ]
    [ ! -e "$GF_RUN/dhcp-events/.seq" ] && [ ! -e "$GF_RUN/dhcp-events/ev-00000001" ]
)
# Exercise real process identity and termination on a harmless private child.
# Override only the executable match predicate; never signal a host daemon.
(
    . "$root/mods/020-managed-switch-files/usr/lib/gateway-failover/process-lock.sh"
    sleep 60 &
    fixture_pid=$!
    trap 'kill "$fixture_pid" 2>/dev/null || :; wait "$fixture_pid" 2>/dev/null || :' EXIT
    fixture_id=$(gf_identity "$fixture_pid")
    gf_wan_client_matches() {
        [ "$1" = "$fixture_pid" ] && [ "$2" = "$fixture_id" ] &&
            [ "$(gf_identity "$1" 2>/dev/null || :)" = "$2" ]
    }
    kill() { return 1; }
    if gf_wan_client_stop "$fixture_pid" "$fixture_id"; then exit 1; fi
    unset -f kill
    gf_wan_client_stop "$fixture_pid" "$fixture_id"
    wait "$fixture_pid" 2>/dev/null || :
    gf_wan_client_exited "$fixture_pid" "$fixture_id"
    trap - EXIT
)
echo 'OK: runtime DHCP repair, read errors, queue inode and private process lifecycle'


# A callback that had already authenticated its parent before waiting on
# the sequence lock must not publish after a new client generation starts.
(
    GF_RUN="$tmp/race-root/ax53-fallback"
    mkdir -p "$GF_RUN/dhcp-events"
    : > "$GF_RUN/dhcp-events/.seq.lock"
    printf '111 222\n' > "$tmp/race-root/active"
    cat > "$stage/process-lock.sh" <<'EOF'
gf_proc_parent() { printf '111\n'; }
gf_identity() { [ "$1" = 111 ] && printf '111 222\n'; }
EOF
    cat > "$stage/platform-l3.sh" <<'EOF'
. "$GF_WAN_FIXTURE_LIB/platform-l3.sh"
gf_l3_load() { GF_WAN_MODE=dhcp GF_WAN=eth1.4094; }
gf_l3_wan_dhcp_identity() {
    cat "$GF_RUN_ROOT/active" || return 1
    : > "$GF_RUN_ROOT/entered"
}
EOF
    exec 9<>"$GF_RUN/dhcp-events/.seq.lock"
    flock -x 9
    (
        exec 9>&-
        GF_LIB_ROOT="$stage" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/race-root" \
            GF_CLOCK_FILE="$tmp/uptime" GF_CLI_PATH="$tmp/no-cli" interface=eth1.4094 \
            ip=192.168.0.91 subnet=255.255.255.0 router=192.168.0.1 lease=3600 \
            sh "$stage/wan-dhcp.script" renew
    ) &
    callback_pid=$!
    trap 'exec 9>&-; wait "$callback_pid" 2>/dev/null || :' EXIT
    n=0
    until [ -e "$tmp/race-root/entered" ]; do
        [ "$n" -lt 5 ] || exit 1
        n=$((n+1)); sleep 1
    done
    printf '333 444\n' > "$tmp/race-root/active"
    exec 9>&-
    wait "$callback_pid"
    [ ! -e "$GF_RUN/dhcp-events/.seq" ]
    [ -z "$(find "$GF_RUN/dhcp-events" -name 'ev-*' -print)" ]
    trap - EXIT
)
echo 'OK: delayed DHCP publisher discarded after generation changes while waiting'
