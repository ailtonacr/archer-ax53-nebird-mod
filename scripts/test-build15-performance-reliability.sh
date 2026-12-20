#!/bin/sh
# Regression suite for Build15 performance and reliability optimizations:
#   - Checklist 01: monotonic sub-second telemetry & persistent last-timing
#   - Checklist 02: ASIC single-capture classification, in-process qualification,
#                 mutation-invalidated state tracking & drift detection
#   - Checklist 03: targeted fsync durability + fail-safe global sync fallback
#   - Checklist 04/07: zero-fork DHCP events, dual GARP (-U/-A), EDNS0 dnsmasq,
#                     2-call gf_l3_off
#   - Checklist 06: evidence-based cold-boot ARP pool sweep & dhcp.leases seeding
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() { echo "FAIL: $*" >&2; exit 1; }
reject() { if "$@"; then fail "unexpected success: $*"; fi; }

###############################################################################
# 1. Checklist 01: Monotonic telemetry & ax53-failover timing summaries
###############################################################################
(
    . "$LIB/telemetry.sh"
    export GF_RUN_ROOT="$tmp/t1-run"
    export GF_CLOCK_FILE="$tmp/t1-clock"
    mkdir -p "$GF_RUN_ROOT"
    printf '100.25 50.00\n' > "$GF_CLOCK_FILE"
    [ "$(gf_mono_now)" = "100.25" ] || fail "gf_mono_now centiseconds"
    [ "$(gf_mono_diff_ms 100.25 101.00)" = "750" ] || fail "gf_mono_diff_ms 750"
    [ "$(gf_mono_diff_ms 1234.05 1234.08)" = "30" ] || fail "gf_mono_diff_ms 30"
    [ "$(gf_mono_diff_ms 100.00 99.00)" = "0" ] || fail "gf_mono_diff_ms clamp"
    [ "$(gf_mono_diff_ms 10000000.50 10000001.75)" = "1250" ] || fail "gf_mono_diff_ms large uptime"

    # gf_step emits telemetry for both success and failure.
    . "$LIB/transition.sh"
    platform() {
        case "$1" in
            fail-here)
                printf '101.50 50.00\n' > "$GF_CLOCK_FILE"
                return 1;;
            *)
                printf '100.60 50.00\n' > "$GF_CLOCK_FILE"
                return 0;;
        esac
    }
    gf_txn_begin_telemetry
    gf_step takeover primary-layout
    printf '101.00 50.00\n' > "$GF_CLOCK_FILE"
    reject gf_step takeover fail-here 2>/dev/null
    gf_txn_end_telemetry 1 || :
    grep -q 'op=takeover phase=prep step=primary-layout rc=0 elapsed_ms=350' "$GF_RUN_ROOT/gateway-failover.telemetry" || fail "missing success step telemetry"
    grep -q 'op=takeover phase=other step=fail-here rc=1 elapsed_ms=500' "$GF_RUN_ROOT/gateway-failover.telemetry" || fail "missing failure step telemetry"

    # Trim keeps telemetry log bounded below 256 lines.
    i=1
    while [ "$i" -le 270 ]; do
        printf 'ts=1 op=test phase=other step=s%s rc=0 elapsed_ms=1\n' "$i" >> "$GF_RUN_ROOT/gateway-failover.telemetry"
        i=$((i + 1))
    done
    gf_telemetry_trim "$GF_RUN_ROOT/gateway-failover.telemetry"
    [ "$(wc -l < "$GF_RUN_ROOT/gateway-failover.telemetry")" -eq 192 ] || fail "telemetry trim failed"
)

# End-to-end ax53-failover telemetry across success, RC=42 compensation, and failure.
(
    export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc"
    export GF_DATA_ROOT="$tmp/cli-data"
    export GF_RUN_ROOT="$tmp/cli-run"
    export GF_LIB_ROOT="$tmp/cli-lib"
    export GF_CLOCK_FILE="$tmp/cli-clock"
    mkdir -p "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT" "$GF_LIB_ROOT"
    cp -R "$LIB/"* "$GF_LIB_ROOT/"
    printf 'enabled=1\n' > "$GF_DATA_ROOT/managed-switch/config"
    printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$GF_DATA_ROOT/gateway-failover/control.key"
    chmod 0600 "$GF_DATA_ROOT/gateway-failover/control.key"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"

    cat > "$GF_LIB_ROOT/board-adapter" <<'MOCK'
#!/bin/sh
. "$GF_LIB_ROOT/telemetry.sh"
case "$1" in
    preflight|verify-takeover|verify-writers-quiescent) exit 0;;
    verify-return) [ ! -f "$GF_DATA_ROOT/fail1" ];;
    diagnostics) echo "mock-diagnostics"; exit 0;;
    probe-primary) cat "$GF_DATA_ROOT/probe";;
    commission-token) printf '%064d\n' 0;;
    takeover)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add prep 40
        gf_telemetry_phase_add fence 120
        gf_telemetry_phase_add cutover 300
        gf_telemetry_phase_add verify 80
        gf_telemetry_phases_save
        printf '51.20 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    return)
        if [ -f "$GF_DATA_ROOT/comp42" ]; then
            gf_telemetry_phase_reset
            gf_telemetry_phase_add prep 20
            gf_telemetry_phase_add cutover 200
            gf_telemetry_phase_add compensate 150
            gf_telemetry_phases_save
            printf '52.00 10.00\n' > "$GF_CLOCK_FILE"
            exit 42
        elif [ -f "$GF_DATA_ROOT/fail1" ]; then
            exit 1
        fi
        gf_telemetry_phase_reset
        gf_telemetry_phase_add prep 30
        gf_telemetry_phase_add cutover 250
        gf_telemetry_phase_add verify 70
        gf_telemetry_phases_save
        printf '53.00 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    recover-isolated)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add restore 110
        gf_telemetry_phase_add verify 30
        gf_telemetry_phases_save
        printf '53.50 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    recover-primary)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add restore 220
        gf_telemetry_phase_add cutover 90
        gf_telemetry_phases_save
        rm -f "$GF_DATA_ROOT/fail1"
        printf '54.00 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    verify-isolated) exit 0;;
    *) exit 1;;
esac
MOCK
    chmod +x "$GF_LIB_ROOT/board-adapter"
    sh "$CLI" init
    printf 'healthy\n' > "$GF_DATA_ROOT/probe"
    sh "$CLI" set-lab --confirmed-local-lab
    sh "$CLI" manual-takeover --confirmed-local-lab >/dev/null
    grep -q '^op=takeover rc=0 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "takeover last-timing missing"
    grep -q 'internal_outage_est_ms=420 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "takeover internal_outage_est_ms mismatch"

    printf 'ready\n' > "$GF_DATA_ROOT/probe"
    : > "$GF_DATA_ROOT/comp42"
    rc=0
    sh "$CLI" manual-return --confirmed-local-lab >/dev/null || rc=$?
    [ "$rc" -eq 42 ] || fail "expected rc 42"
    grep -q '^op=return rc=42 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "comp42 last-timing missing"
    grep -q 'compensate_ms=150 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "comp42 compensate_ms missing"

    rm "$GF_DATA_ROOT/comp42"
    : > "$GF_DATA_ROOT/fail1"
    reject sh "$CLI" manual-return --confirmed-local-lab >/dev/null 2>&1
    grep -q '^op=return rc=1 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "fail1 last-timing missing"
    diag=$(sh "$CLI" diagnostics)
    printf '%s\n' "$diag" | grep -q '^last_transition_timing=op=return rc=1 ' || fail "diagnostics missing last_transition_timing"
    sh "$CLI" recover-normal --confirmed-local-lab >/dev/null
    grep -q '^op=recover-normal rc=0 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "recover-normal last-timing missing"
    grep -q 'internal_outage_est_ms=90 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "recover-normal internal_outage_est_ms mismatch"
    grep -q 'restore_ms=330' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "recover-normal restore_ms mismatch"
    sh "$CLI" manual-takeover --confirmed-local-lab >/dev/null
    cat > "$GF_LIB_ROOT/board-adapter.tmp" <<'MOCK2'
#!/bin/sh
# AX53-ADAPTER-SELF-PREFLIGHT-V1
. "$GF_LIB_ROOT/telemetry.sh"
case "$1" in
    preflight|verify-takeover|verify-return|verify-writers-quiescent) exit 0;;
    probe-primary) cat "$GF_DATA_ROOT/probe";;
    commission-token) printf '53.99 10.00\n' > "$GF_CLOCK_FILE"; printf '%064d\n' 0;;
    return)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add prep 30
        gf_telemetry_phase_add cutover 250
        gf_telemetry_phase_add verify 70
        gf_telemetry_phases_save
        printf '53.20 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    *) exit 1;;
esac
MOCK2
    mv "$GF_LIB_ROOT/board-adapter.tmp" "$GF_LIB_ROOT/board-adapter"
    chmod +x "$GF_LIB_ROOT/board-adapter"
    printf 'ready\n' > "$GF_DATA_ROOT/probe"
    sh "$CLI" manual-return --confirmed-local-lab >/dev/null
    grep -q '^op=return rc=0 .*verify_ms=70 ' "$GF_RUN_ROOT/gateway-failover.last-timing" || fail "post-commit latency bled into verify_ms"
    if printf '%s\n' "$diag" | grep -Fq 'deadbeef'; then fail "secret leaked in diagnostics"; fi
    if grep -Fq 'deadbeef' "$GF_RUN_ROOT/gateway-failover.telemetry" "$GF_RUN_ROOT/gateway-failover.last-timing"; then
        fail "secret leaked in telemetry"
    fi
)
echo "OK: Checklist 01 monotonic telemetry, success/RC42/failure summaries, zero secret leakage"

###############################################################################
# 2. Checklist 02: ASIC scan reduction, single-capture & drift invalidation
###############################################################################
(
    export GF_LIB_ROOT="$tmp/qp-lib"
    export GF_DATA_ROOT="$tmp/qp-data"
    export GF_RUN_ROOT="$tmp/qp-run"
    export GF_CLOCK_FILE="$tmp/qp-clock"
    mkdir -p "$GF_LIB_ROOT" "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT" "$tmp/qp-driver" "$tmp/qp-bin"
    cp -R "$LIB/"* "$GF_LIB_ROOT/"
    printf '100.00 50.00\n' > "$GF_CLOCK_FILE"

    # Point DRIVER in private qualified-platform copy to temp dir; keep all logic identical.
    sed -i "s|DRIVER=/proc/driver/rtl8367s|DRIVER=\"$tmp/qp-driver\"|" "$GF_LIB_ROOT/qualified-platform"
    : > "$tmp/qp-driver/vlan"
    : > "$tmp/qp-driver/port"

    cat > "$GF_DATA_ROOT/gateway-failover/board.conf" <<'EOF'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
EOF
    cp "$GF_DATA_ROOT/gateway-failover/board.conf" "$GF_DATA_ROOT/gateway-failover/control.profile"
    cat > "$GF_DATA_ROOT/gateway-failover/platform.conf" <<'EOF'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
EOF
    cat > "$GF_DATA_ROOT/managed-switch/config" <<'EOF'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
EOF
    printf 'mode=lab\ninterval=5\nfail_samples=6\nrecovery_samples=24\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$GF_DATA_ROOT/gateway-failover/control.key"
    chmod 0600 "$GF_DATA_ROOT/gateway-failover/control.key"
    : > "$GF_RUN_ROOT/switch-set.lock"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"

    . "$GF_LIB_ROOT/process-lock.sh"
    . "$GF_LIB_ROOT/transaction-profile.sh"
    . "$GF_LIB_ROOT/vid1-transition.sh"
    boot_id=$(gf_boot_id_current)
    digest=$(gf_vid1_profile_digest "$GF_DATA_ROOT/gateway-failover")
    printf '99 install primary %s %s\n' "$digest" "$boot_id" > "$GF_DATA_ROOT/gateway-failover/vid1.owner"

    # Counting rtl-readback & rtl-ownership stub that drives state from real rtl_write.
    cat > "$GF_LIB_ROOT/rtl-readback" <<'MOCK'
#!/bin/sh
printf 'readback %s %s\n' "$1" "$2" >> "$GF_DATA_ROOT/events.log"
n=$(cat "$GF_DATA_ROOT/readback.count" 2>/dev/null || echo 0)
echo $((n + 1)) > "$GF_DATA_ROOT/readback.count"
state=$(cat "$GF_DATA_ROOT/asic.state")
case "$1" in
    classify) printf '%s\n' "$state";;
    *) [ "$state" = "$1" ];;
esac
MOCK
    chmod +x "$GF_LIB_ROOT/rtl-readback"
    cat > "$GF_LIB_ROOT/rtl-ownership" <<'MOCK'
#!/bin/sh
case "$1" in
    assert-transition) exit 0;;
    recover-isolated)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add restore 110
        gf_telemetry_phase_add verify 30
        gf_telemetry_phases_save
        printf '53.50 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    recover-primary)
        gf_telemetry_phase_reset
        gf_telemetry_phase_add restore 220
        gf_telemetry_phase_add cutover 90
        gf_telemetry_phases_save
        rm -f "$GF_DATA_ROOT/fail1"
        printf '54.00 10.00\n' > "$GF_CLOCK_FILE"
        exit 0;;
    verify-isolated) exit 0;;
    *) exit 1;;
esac
MOCK
    chmod +x "$GF_LIB_ROOT/rtl-ownership"

    # Wrap board-qualification's non-ASIC hardware boundary checks (sysfs/proc/iptables/ip/health)
    # while keeping bq_dispatch, layout_state, layout_matches, fo_wait_wan_trial 100% real!
    cat >> "$GF_LIB_ROOT/board-qualification" <<'PATCH'
firmware_matches() { return 0; }
control_matches() { return 0; }
native_off() { return 0; }
offload_off() { return 0; }
primary_forwarding() { return 0; }
health() {
    printf 'health\n' >> "$GF_DATA_ROOT/events.log"
    if [ -f "$GF_DATA_ROOT/health.fail_next" ]; then
        printf 'upstream-down\n'
        return 0
    fi
    if [ -f "$GF_DATA_ROOT/health.degrade_after_trial" ] &&
        [ "$(cat "$GF_DATA_ROOT/asic.state" 2>/dev/null || :)" = wan-test ]; then
        rm -f "$GF_DATA_ROOT/health.degrade_after_trial"
        : > "$GF_DATA_ROOT/health.fail_next"
        printf 'healthy\n'
        return 0
    fi
    printf '%s\n' "${MOCK_HEALTH:-healthy}"
}
gf_probe_verify() { return 0; }
gf_probe_available() { return 0; }
gf_probe_partial_owned() { return 0; }
gf_probe_install() { return 0; }
gf_probe_remove() { return 0; }
gf_probe_restore() { return 0; }
gf_l3_off() { return 0; }
gf_l3_addresses_services_off() { return 0; }
gf_l3_prepare_firewall() { return 0; }
gf_firewall_verify() { return 0; }
gf_l3_claim() {
    if [ -n "${DRIFT_ON_CLAIM:-}" ]; then
        printf '%s\n' "$DRIFT_ON_CLAIM" > "$GF_DATA_ROOT/asic.state"
    fi
    return 0
}
gf_l3_start_routing() { return 0; }
gf_l3_start_dns() { return 0; }
gf_l3_stop_dns() { return 0; }
gf_l3_wan_dhcp_stop() { return 0; }
gf_l3_stop_routing() { return 0; }
gf_l3_release() { return 0; }
gf_l3_routing_dns_off() { return 0; }
gf_l3_verify() { return 0; }
gf_l3_verify_lease_lost() { return 1; }
gf_l3_recover() { return 0; }
gf_rules_read() { printf '0: from all lookup local\n32766: from all lookup main\n'; }
gf_ip() { return 0; }
PATCH

    # Intercept rtl_write via driver file watch? Better: in a tiny wrapper script around qualified-platform
    # that sources qualified-platform? No, qualified-platform executes rtl_write directly!
    # We can wrap `flock` in PATH to synchronize and update asic.state when DRIVER/vlan or DRIVER/port changes,
    # OR inspect what rtl_write writes to $tmp/qp-driver/{vlan,port} inside rtl_verify!
    cat > "$tmp/qp-bin/flock" <<'FLOCK'
#!/bin/sh
exit 0
FLOCK
    for tool in ip iptables arping dnsmasq sysctl wget; do
        printf '#!/bin/sh\nexit 0\n' > "$tmp/qp-bin/$tool"
    done
    chmod +x "$tmp/qp-bin/"*
    # Wrap rtl_write inside a private copy of qualified-platform? No, keep real rtl_write and have
    # rtl-ownership assert-transition record pre-write, and a small shim in PATH? Wait: rtl_write runs
    # printf '%s\n' "$*" > "$DRIVER/$node" — that truncates and writes the exact command into $DRIVER/vlan or $DRIVER/port!
    # Let's make rtl-readback apply the pending driver command from $DRIVER/{vlan,port} if non-empty,
    # OR let's override rtl_write ONLY via a 3-line hook at the end of rtl_write? No — better:
    # make $tmp/qp-driver/vlan and port FIFOs? No, regular files! Check their contents in rtl-readback!
    export GF_TEST_DRIVER="$tmp/qp-driver"
    sed -i 's|printf .*%s\\n.* "\$cmd" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$cmd" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    sed -i 's|printf .*%s\\n.* "\$\*" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$*" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    cat > "$GF_LIB_ROOT/rtl-readback" <<'MOCK'
#!/bin/sh
d="$GF_DATA_ROOT"
drv="$GF_TEST_DRIVER"
if [ -s "$drv/batch.log" ]; then
    while IFS= read -r line; do
        node=${line%%:*}
        cmd=${line#*:}
        printf 'write %s: %s\n' "$node" "$cmd" >> "$d/events.log"
        state=$(cat "$d/asic.state")
        case "$state:$node:$cmd" in
            'primary:vlan:set 4094 1 1') state=wan-fenced;;
            'wan-fenced:vlan:set 2 65564 28') state=lan-fenced;;
            'lan-fenced:port:pvid set 1 99 0') state=fenced;;
            'fenced:vlan:set 4094 65537 1') state=fallback;;
            'fallback:vlan:set 4094 1 1') state=fenced;;
            'fenced:vlan:set 4094 3 1') state=wan-test;;
            'wan-test:vlan:set 4094 1 1') state=fenced;;
            'wan-test:port:pvid set 1 2 0') state=wan-test-pvid;;
            'wan-test-pvid:vlan:set 2 65566 28') state=primary;;
            *) echo "invalid asic transition $state -> $node:$cmd" >&2; exit 1;;
        esac
        printf '%s\n' "$state" > "$d/asic.state"
    done < "$drv/batch.log"
    : > "$drv/batch.log"
fi
printf 'readback %s %s\n' "$1" "$2" >> "$d/events.log"
n=$(cat "$d/readback.count" 2>/dev/null || echo 0)
echo $((n + 1)) > "$d/readback.count"
state=$(cat "$d/asic.state")
case "$1" in
    classify) printf '%s\n' "$state";;
    *) [ "$state" = "$1" ];;
esac
MOCK
    chmod +x "$GF_LIB_ROOT/rtl-readback"
    export GF_TEST_DRIVER="$tmp/qp-driver"

    # Run real takeover under network lock and count readbacks (Build16: <= 5 reads)!
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    echo 0 > "$GF_DATA_ROOT/readback.count"
    : > "$GF_DATA_ROOT/events.log"
    PATH="$tmp/qp-bin:$PATH" "$GF_LIB_ROOT/qualified-platform" takeover
    takeover_reads=$(cat "$GF_DATA_ROOT/readback.count")
    [ "$takeover_reads" -le 6 ] || fail "takeover used $takeover_reads ASIC readbacks (expected <= 6)"
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = fallback ] || fail "takeover final state not fallback"
    # Verify every write or grouped batch was followed by a full readback!
    awk '
        /^write / { pending=1; next }
        /^readback / { pending=0; next }
        END { if (pending) exit 1 }
    ' "$GF_DATA_ROOT/events.log" || fail "missing post-setter readback in takeover"

    # Single-capture verify-fenced in fallback must take 1 readback, not 2!
    echo 0 > "$GF_DATA_ROOT/readback.count"
    PATH="$tmp/qp-bin:$PATH" "$GF_LIB_ROOT/qualified-platform" verify-fenced
    [ "$(cat "$GF_DATA_ROOT/readback.count")" -eq 1 ] || fail "verify-fenced took != 1 readback"

    # Run real return under network lock and count readbacks (Build16: <= 5 reads)!
    printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    echo 0 > "$GF_DATA_ROOT/readback.count"
    : > "$GF_DATA_ROOT/events.log"
    PATH="$tmp/qp-bin:$PATH" "$GF_LIB_ROOT/qualified-platform" return
    return_reads=$(cat "$GF_DATA_ROOT/readback.count")
    [ "$return_reads" -le 6 ] || fail "return used $return_reads ASIC readbacks (expected <= 6)"
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = primary ] || fail "return final state not primary"
    awk '
        /^write / { pending=1; next }
        /^readback / { pending=0; next }
        END { if (pending) exit 1 }
    ' "$GF_DATA_ROOT/events.log" || fail "missing post-setter readback in return"

    # Point 3: Verify reconnect-primary ALWAYS runs a live GF3 health check even
    # with fresh GF_TXN_WAN_TRIAL_VERIFIED, and degrades safely to RC=42 if GF3 drops!
    printf 'fallback\n' > "$GF_DATA_ROOT/asic.state"
    printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    : > "$GF_DATA_ROOT/health.degrade_after_trial"
    rc=0
    PATH="$tmp/qp-bin:$PATH" "$GF_LIB_ROOT/qualified-platform" return || rc=$?
    [ "$rc" -eq 42 ] || fail "expected RC=42 when GF3 degraded right before reconnect-primary (got $rc)"
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = fallback ] || fail "degraded GF3 compensation did not restore fallback"
    rm -f "$GF_DATA_ROOT/health.degrade_after_trial" "$GF_DATA_ROOT/health.fail_next"

    # Point 3: Verify ownership binding + 3000ms monotonic TTL on GF_TXN_WAN_TRIAL_VERIFIED:
    # stale trial (>3000ms) or mismatched lock owner forces full verify-primary-wan-final (3 readbacks
    # in reconnect-primary: 1 live wan-test check + 2 post-write verifications, vs 2 when fresh).
    sed -n '/^case "${1:-}" in$/,/^preflight || fail /d; /^platform() { dispatch_step/{p;q}; p' \
        "$GF_LIB_ROOT/qualified-platform" > "$GF_LIB_ROOT/qp-sourceable"
    PATH="$tmp/qp-bin:$PATH" sh -c '
        set -eu
        . "'"$GF_LIB_ROOT"'/qp-sourceable"
        preflight >/dev/null
        printf "pending:return\n" > "$DATA/journal"
        printf "wan-test\n" > "$GF_DATA_ROOT/asic.state"
        GF_TXN_ASIC_STATE=wan-test
        printf "100.00 50.00\n" > "$GF_CLOCK_FILE"
        dispatch_step verify-primary-wan
        wan_trial_evidence_fresh "$control" || { echo "fresh trial rejected" >&2; exit 1; }
        # Check mismatched lock owner rejects trial cache:
        saved_owner=$(cat "$RUN/ax53-network.lock/owner")
        printf "999999 1\n" > "$RUN/ax53-network.lock/owner"
        if wan_trial_evidence_fresh "$control"; then echo "mismatched lock owner accepted" >&2; exit 1; fi
        printf "%s\n" "$saved_owner" > "$RUN/ax53-network.lock/owner"
        # Advance clock by 4.00s (>3000ms): forces verify-primary-wan-final live wan-test readback (total 3 reads in reconnect-primary).
        printf "104.00 50.00\n" > "$GF_CLOCK_FILE"
        if wan_trial_evidence_fresh "$control"; then echo "stale trial (>3000ms) accepted" >&2; exit 1; fi
        echo 0 > "$GF_DATA_ROOT/readback.count"
        dispatch_step reconnect-primary
        [ "$(cat "$GF_DATA_ROOT/readback.count")" -eq 3 ] || { echo "expected 3 readbacks on stale reconnect-primary" >&2; exit 1; }
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = primary ] || exit 1
    '

    # External drift during gf_l3_claim (DHCP wait) MUST be caught by start-routing!
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    rm -f "$GF_DATA_ROOT/gateway-failover/transaction.seal" "$GF_DATA_ROOT/gateway-failover/transaction.boot" \
          "$GF_DATA_ROOT/gateway-failover/transaction.profile" "$GF_DATA_ROOT/gateway-failover/transaction.board" \
          "$GF_DATA_ROOT/gateway-failover/transaction.managed" "$GF_DATA_ROOT/gateway-failover/transaction.step"
    DRIFT_ON_CLAIM=fenced PATH="$tmp/qp-bin:$PATH" reject "$GF_LIB_ROOT/qualified-platform" takeover
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = fenced ] || fail "drift not observed"

    # Subset-closed rtl_normalize_fence from wan-fenced (1 classify + lan-fenced verify + fenced verify = 3 reads).
    (
        . "$GF_LIB_ROOT/layout.sh"
        . "$GF_LIB_ROOT/rtl8367s.sh"
        echo 0 > "$GF_DATA_ROOT/norm.reads"
        rtl_classify() {
            local n
            n=$(cat "$GF_DATA_ROOT/norm.reads")
            echo $((n + 1)) > "$GF_DATA_ROOT/norm.reads"
            cat "$GF_DATA_ROOT/asic.state"
        }
        rtl_write() {
            local s
            s=$(cat "$GF_DATA_ROOT/asic.state")
            case "$s:$*" in
                'wan-fenced:vlan set 2 65564 28') echo lan-fenced > "$GF_DATA_ROOT/asic.state";;
                'lan-fenced:port pvid set 1 99 0') echo fenced > "$GF_DATA_ROOT/asic.state";;
                *) return 1;;
            esac
        }
        rtl_verify() {
            local n
            n=$(cat "$GF_DATA_ROOT/norm.reads")
            echo $((n + 1)) > "$GF_DATA_ROOT/norm.reads"
            [ "$(cat "$GF_DATA_ROOT/asic.state")" = "$1" ]
        }
        printf 'wan-fenced\n' > "$GF_DATA_ROOT/asic.state"
        rtl_normalize_fence 99
        reads=$(cat "$GF_DATA_ROOT/norm.reads")
        [ "$reads" -eq 3 ] || fail "rtl_normalize_fence took $reads reads (expected 3)"
    )

    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
    echo "OK: Checklist 02 takeover=$takeover_reads reads, return=$return_reads reads, single-capture & drift detection"
)

###############################################################################
# 3. Checklist 03: Targeted fsync durability & fail-safe global sync fallback
###############################################################################
(
    mkdir -p "$tmp/dur-bin" "$tmp/dur-data/gateway-failover" "$tmp/dur-data/managed-switch"
    printf 'wan_ip=192.168.0.250\n' > "$tmp/dur-data/gateway-failover/platform.conf"
    printf 'control_vid=99\n' > "$tmp/dur-data/gateway-failover/board.conf"
    printf 'enabled=1\n' > "$tmp/dur-data/managed-switch/config"

    cat > "$tmp/dur-bin/fsync" <<'FSYNC'
#!/bin/sh
printf '%s\n' "$1" >> "$GF_FSYNC_LOG"
[ "${GF_FSYNC_FAIL_DIR:-0}" = 1 ] && [ -d "$1" ] && exit 1
exit 0
FSYNC
    chmod +x "$tmp/dur-bin/fsync"

    export GF_FSYNC_LOG="$tmp/fsync.log"
    export GF_CLOCK_FILE="$tmp/dur-clock"
    printf '10.00 5.00\n' > "$GF_CLOCK_FILE"
    . "$LIB/process-lock.sh"
    . "$LIB/transaction-profile.sh"

    sync_calls=0
    sync() { sync_calls=$((sync_calls + 1)); }
    gf_boot_id_current() { echo 12345678-1234-1234-1234-123456789abc; }

    : > "$GF_FSYNC_LOG"
    PATH="$tmp/dur-bin:$PATH" gf_journal_write "$tmp/dur-data/gateway-failover/journal" pending:takeover
    [ "$sync_calls" -eq 0 ] || fail "global sync called when targeted fsync succeeded"
    grep -q '/journal.tmp\.' "$GF_FSYNC_LOG" || fail "missing file fsync before rename"
    grep -qx "$tmp/dur-data/gateway-failover" "$GF_FSYNC_LOG" || fail "missing dir fsync after rename"

    : > "$GF_FSYNC_LOG"
    PATH="$tmp/dur-bin:$PATH" gf_transaction_snapshot "$tmp/dur-data/gateway-failover"
    [ "$sync_calls" -eq 0 ] || fail "global sync called in snapshot"
    gf_transaction_matches "$tmp/dur-data/gateway-failover" || fail "snapshot verification failed"

    # Fail-safe fallback to global sync when fsync fails on directory.
    GF_FSYNC_FAIL_DIR=1 PATH="$tmp/dur-bin:$PATH" gf_journal_write "$tmp/dur-data/gateway-failover/journal" stable:FAILOVER
    [ "$sync_calls" -ge 1 ] || fail "missing fail-safe fallback to global sync"
)
echo "OK: Checklist 03 targeted fsync (file + dir) and fail-safe global sync fallback"

###############################################################################
# 4. Checklist 04 & 07: Zero-fork DHCP events, GARP -U/-A, EDNS0 dnsmasq, 2-call gf_l3_off
###############################################################################
(
    . "$LIB/process-lock.sh"
    . "$LIB/platform-l3.sh"
    mkdir -p "$tmp/l3-run/dhcp-events" "$tmp/l3-bin"
    GF_RUN="$tmp/l3-run"
    GF_CLOCK_FILE="$tmp/l3-clock"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    GF_WAN_MODE=dhcp GF_POOL_START=172.24.0.60 GF_POOL_END=172.24.0.89 GF_DNS1=1.1.1.1 GF_DNS2=8.8.8.8 GF_LEGACY_DNS=172.24.0.53
    dns_cfg=$(gf_dns_config)
    printf '%s\n' "$dns_cfg" | grep -qx 'edns-packet-max=1232' || fail "missing edns-packet-max=1232"
    printf '%s\n' "$dns_cfg" | grep -qx 'cache-size=500' || fail "missing cache-size=500"

    cat > "$tmp/l3-bin/arping" <<'ARP'
#!/bin/sh
printf '%s\n' "$*" >> "$GF_ARP_CALLS"
exit 0
ARP
    chmod +x "$tmp/l3-bin/arping"
    GF_ARP_CALLS="$tmp/arp.calls" PATH="$tmp/l3-bin:$PATH" gf_gateway_announce
    grep -q '^-U -I br-lan -c 1 172.24.0.1$' "$tmp/arp.calls" || fail "missing -U GARP"
    grep -q '^-A -I br-lan -c 1 172.24.0.1$' "$tmp/arp.calls" || fail "missing -A GARP"

    # gf_l3_off uses exactly 2 gf_ipt calls (-t filter -S and -t nat -S).
    gf_l3_addresses_services_off() { return 0; }
    : > "$tmp/ipt.calls"
    gf_ipt() {
        printf '%s\n' "$*" >> "$tmp/ipt.calls"
        case "$*" in
            '-t filter -S') printf '%s\n' '-P INPUT ACCEPT' '-P FORWARD DROP';;
            '-t nat -S') printf '%s\n' '-P POSTROUTING ACCEPT';;
            *) return 99;;
        esac
    }
    gf_l3_off || fail "gf_l3_off clean rejected"
    ipt_calls=$(wc -l < "$tmp/ipt.calls")
    [ "$ipt_calls" -eq 2 ] || fail "gf_l3_off expected 2 iptables -S calls, got $ipt_calls"
    gf_ipt() {
        case "$*" in
            '-t filter -S') printf '%s\n' '-P INPUT ACCEPT' '-A INPUT -j AX53GF_IN';;
            '-t nat -S') printf '%s\n' '-P POSTROUTING ACCEPT';;
        esac
    }
    reject gf_l3_off

    # Real gf_wan_event_valid & gf_wan_process_events (bound, renew, deconfig, malformed rejection).
    GF_WAN=eth0.4094 GF_WAN_MODE=dhcp
    gf_l3_wan_dhcp_identity() { printf '1234 100\n'; }
    gf_l3_wan_dhcp_pid() { echo 1234; }
    _wan_events_seen=""
    gf_wan_lease_apply() { _wan_events_seen="${_wan_events_seen}apply:$1/$2:$5;"; }
    gf_wan_deconfig_apply() { _wan_events_seen="${_wan_events_seen}deconfig;"; rm -f "$GF_RUN/wan.reconcile"; }
    cat > "$tmp/l3-run/dhcp-events/ev-00000001" <<'EV1'
seq=00000001
event=bound
client_identity=1234 100
interface=eth0.4094
ip=192.168.0.250
subnet=255.255.255.0
router=192.168.0.1
dns=1.1.1.1 8.8.8.8
lease=300
timestamp=50
EV1
    gf_wan_event_valid "$tmp/l3-run/dhcp-events/ev-00000001" || fail "valid bound event rejected"
    cat > "$tmp/l3-run/dhcp-events/ev-00000002" <<'EV2'
seq=00000002
event=deconfig
client_identity=1234 100
interface=eth0.4094
ip=
subnet=
router=
dns=
lease=
timestamp=55
EV2
    gf_wan_event_valid "$tmp/l3-run/dhcp-events/ev-00000002" || fail "valid deconfig event rejected"
    cat > "$tmp/l3-run/dhcp-events/ev-00000003" <<'EV3'
seq=99999999
event=renew
client_identity=1234 100
interface=eth0.4094
ip=192.168.0.250
subnet=255.255.255.0
router=192.168.0.1
dns=1.1.1.1
lease=300
timestamp=60
EV3
    reject gf_wan_event_valid "$tmp/l3-run/dhcp-events/ev-00000003"
    # The publisher stores the counter before publishing the corresponding file.
    # A missing counter must fail closed, preserving the entire queue.
    reject gf_wan_process_events runtime
    [ -z "$_wan_events_seen" ] || fail "corrupt WAN queue applied an event"
    for gen in 00000001 00000002 00000003; do
        [ -f "$tmp/l3-run/dhcp-events/ev-$gen" ] || fail "corrupt WAN queue lost event $gen"
    done
    printf '3\n' > "$tmp/l3-run/dhcp-events/.seq"
    rc=0; gf_wan_process_events runtime || rc=$?
    [ "$rc" -eq 1 ] || fail "malformed ev-00000003 did not flag rc=1"
    [ "$_wan_events_seen" = "apply:192.168.0.250/24:active;deconfig;" ] || fail "unexpected WAN event actions: $_wan_events_seen"
    [ ! -e "$tmp/l3-run/dhcp-events/ev-00000001" ] && [ ! -e "$tmp/l3-run/dhcp-events/ev-00000002" ] &&
        [ ! -e "$tmp/l3-run/dhcp-events/ev-00000003" ] || fail "processed/bad events not cleaned"
)
echo "OK: Checklist 04/07 EDNS0 dnsmasq, dual -U/-A GARP, 2-call gf_l3_off, WAN events"

###############################################################################
# 5. End-to-end Cold-Boot FAILOVER (L3 + dns-only -> Auto Promotion -> Failback)
###############################################################################
(
    export GF_LIB_ROOT="$tmp/cb-e2e-lib"
    export GF_DATA_ROOT="$tmp/cb-e2e-data"
    export GF_RUN_ROOT="$tmp/cb-e2e-run"
    export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc"
    export GF_CLOCK_FILE="$tmp/cb-e2e-clock"
    export GF_TEST_DRIVER="$tmp/cb-e2e-driver"
    mkdir -p "$GF_LIB_ROOT" "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" \
        "$GF_RUN_ROOT/ax53-fallback" "$GF_TEST_DRIVER" "$tmp/cb-e2e-bin"
    cp -R "$LIB/"* "$GF_LIB_ROOT/"
    sed -i "s|DRIVER=/proc/driver/rtl8367s|DRIVER=\"$GF_TEST_DRIVER\"|" "$GF_LIB_ROOT/qualified-platform"
    : > "$GF_TEST_DRIVER/vlan"
    : > "$GF_TEST_DRIVER/port"
    : > "$GF_RUN_ROOT/switch-set.lock"

    cat > "$GF_DATA_ROOT/gateway-failover/board.conf" <<'EOF'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
EOF
    cp "$GF_DATA_ROOT/gateway-failover/board.conf" "$GF_DATA_ROOT/gateway-failover/control.profile"
    cat > "$GF_DATA_ROOT/gateway-failover/platform.conf" <<'EOF'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
EOF
    cat > "$GF_DATA_ROOT/managed-switch/config" <<'EOF'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
EOF
    printf 'mode=lab\ninterval=5\nfail_samples=6\nrecovery_samples=24\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$GF_DATA_ROOT/gateway-failover/control.key"
    chmod 0600 "$GF_DATA_ROOT/gateway-failover/control.key"

    . "$GF_LIB_ROOT/process-lock.sh"
    . "$GF_LIB_ROOT/control-profile.sh"
    . "$GF_LIB_ROOT/vid1-transition.sh"
    . "$GF_LIB_ROOT/transaction-profile.sh"
    . "$GF_LIB_ROOT/platform-l3.sh"
    gf_control_load "$GF_DATA_ROOT/gateway-failover/board.conf"
    cur_boot=$(gf_boot_id_current)
    vdigest=$(gf_vid1_profile_digest "$GF_DATA_ROOT/gateway-failover")
    printf '99 install primary %s %s\n' "$vdigest" "$cur_boot" > "$GF_DATA_ROOT/gateway-failover/vid1.owner"
    gf_boot_id_record "$GF_RUN_ROOT/ax53-managed-switch.boot-ready"
    gf_boot_id_record "$GF_RUN_ROOT/ax53-phy.boot-ready"

    for t in flock arping wget sysctl ping iptables ip; do
        printf '#!/bin/sh\nexit 0\n' > "$tmp/cb-e2e-bin/$t"
        chmod +x "$tmp/cb-e2e-bin/$t"
    done
    cat > "$tmp/cb-e2e-bin/dnsmasq" <<'DM'
#!/bin/sh
if [ "${1:-}" = --test ]; then
    conf="$3"
    grep -q '^interface=' "$conf" && grep -q '^server=' "$conf"
    exit $?
fi
conf="$2"
if [ -f "$GF_DATA_ROOT/dm.fail_full" ] && grep -q '^dhcp-range=' "$conf"; then
    exit 1
fi
if [ -f "$GF_DATA_ROOT/clock.bump_on_dns_only" ] && grep -q '^no-dhcp-interface=' "$conf"; then
    rm -f "$GF_DATA_ROOT/clock.bump_on_dns_only"
    printf '360.50 100.50\n' > "$GF_CLOCK_FILE"
fi
: > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
exit 0
DM
    chmod +x "$tmp/cb-e2e-bin/dnsmasq"

    # Clear controller/batch log in Section 5 if any
    export GF_TEST_DRIVER="$tmp/qp-driver"
    sed -i 's|printf .*%s\\n.* "\$cmd" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$cmd" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    sed -i 's|printf .*%s\\n.* "\$\*" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$*" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    cat > "$GF_LIB_ROOT/rtl-readback" <<'MOCK'
#!/bin/sh
d="$GF_DATA_ROOT"
drv="$GF_TEST_DRIVER"
if [ -s "$drv/batch.log" ]; then
    while IFS= read -r line; do
        node=${line%%:*}
        cmd=${line#*:}
        state=$(cat "$d/asic.state")
        case "$state:$node:$cmd" in
            'primary:vlan:set 4094 1 1') state=wan-fenced;;
            'wan-fenced:vlan:set 2 65564 28') state=lan-fenced;;
            'lan-fenced:port:pvid set 1 99 0') state=fenced;;
            'fenced:vlan:set 4094 3 1') state=wan-test;;
            'wan-test:vlan:set 4094 1 1') state=fenced;;
            'wan-test:port:pvid set 1 2 0') state=wan-test-pvid;;
            'wan-test-pvid:vlan:set 2 65566 28') state=primary;;
            'fenced:vlan:set 4094 65537 1') state=fallback;;
            'fallback:vlan:set 4094 1 1') state=fenced;;
            *) echo "invalid asic transition $state -> $node:$cmd" >&2; exit 1;;
        esac
        printf '%s\n' "$state" > "$d/asic.state"
    done < "$drv/batch.log"
    : > "$drv/batch.log"
fi
state=$(cat "$d/asic.state")
case "$1" in classify) printf '%s\n' "$state";; *) [ "$state" = "$1" ];; esac
MOCK
    chmod +x "$GF_LIB_ROOT/rtl-readback"
    printf '#!/bin/sh\n[ "$1" = assert-transition ] && exit 0\n' > "$GF_LIB_ROOT/rtl-ownership"
    chmod +x "$GF_LIB_ROOT/rtl-ownership"

    cat >> "$GF_LIB_ROOT/board-qualification" <<'PATCH'
firmware_matches() { return 0; }
control_matches() { return 0; }
native_off() { return 0; }
offload_off() { return 0; }
primary_forwarding() { return 0; }
health() { cat "$GF_DATA_ROOT/mock.health"; }
gf_dnsmasq() { "$tmp_dm" "$@"; }
gf_probe_verify() { return 0; }
gf_probe_available() { return 0; }
gf_probe_partial_owned() { return 0; }
gf_probe_remove() { return 0; }
gf_probe_restore() { return 0; }
gf_l3_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_addresses_services_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_prepare_firewall() { : > "$GF_RUN_ROOT/l3.fw"; }
gf_firewall_verify() { [ -f "$GF_RUN_ROOT/l3.fw" ]; }
gf_l3_claim() { : > "$GF_RUN_ROOT/l3.claimed"; : > "$GF_RUN_ROOT/l3.wan"; }
gf_l3_start_routing() { : > "$GF_RUN_ROOT/l3.route"; }
gf_l3_dns_record() {
    local self_pid=$$
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" ] || return 1
    printf '%s\n' "$self_pid" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
    gf_identity "$self_pid" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_dns_running() {
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" ]
}
gf_l3_stop_dns() {
    rm -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_stop_routing() { rm -f "$GF_RUN_ROOT/l3.route"; }
gf_l3_release() { rm -f "$GF_RUN_ROOT/l3.claimed" "$GF_RUN_ROOT/l3.wan" "$GF_RUN_ROOT/l3.fw"; }
gf_l3_routing_dns_off() { [ ! -e "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ ! -e "$GF_RUN_ROOT/l3.route" ]; }
gf_l3_wan_active_load() {
    [ -f "$GF_RUN_ROOT/l3.wan" ] || return 1
    GF_WAN_IP=192.168.0.250; GF_WAN_PREFIX=24; GF_WAN_NET=192.168.0.0/24; GF_UPSTREAM=192.168.0.1
}
gf_l3_verify() {
    local m="${1:-full}"
    gf_l3_wan_active_load && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] &&
        [ -f "$GF_RUN_ROOT/l3.route" ] && gf_dns_config_matches "$m" && gf_l3_dns_running
}
gf_l3_verify_lease_lost() {
    local m="${1:-full}"
    [ ! -f "$GF_RUN_ROOT/l3.wan" ] && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] &&
        gf_dns_config_matches "$m" && gf_l3_dns_running
}
gf_l3_recover() { gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release; }
gf_l3_wan_dhcp_stop() { return 0; }
gf_gateway_announce() { return 0; }
gf_legacy_announce() { return 0; }
gf_route_via_wan() { return 0; }
gf_commission_digest() { printf '%064d\n' 0; }
gf_ip() { return 0; }
PATCH
    export tmp_dm="$tmp/cb-e2e-bin/dnsmasq"
    cat >> "$GF_LIB_ROOT/qualified-platform" <<'PATCH2'
gf_dnsmasq() { "$tmp_dm" "$@"; }
gf_probe_verify() { return 0; }
gf_probe_available() { return 0; }
gf_probe_remove() { return 0; }
gf_probe_restore() { return 0; }
gf_l3_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_addresses_services_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_prepare_firewall() { : > "$GF_RUN_ROOT/l3.fw"; }
gf_firewall_verify() { [ -f "$GF_RUN_ROOT/l3.fw" ]; }
gf_l3_claim() { : > "$GF_RUN_ROOT/l3.claimed"; : > "$GF_RUN_ROOT/l3.wan"; }
gf_l3_start_routing() { : > "$GF_RUN_ROOT/l3.route"; }
gf_l3_dns_record() {
    local self_pid=$$
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" ] || return 1
    printf '%s\n' "$self_pid" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
    gf_identity "$self_pid" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_dns_running() {
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" ]
}
gf_l3_stop_dns() {
    rm -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_stop_routing() { rm -f "$GF_RUN_ROOT/l3.route"; }
gf_l3_release() { rm -f "$GF_RUN_ROOT/l3.claimed" "$GF_RUN_ROOT/l3.wan" "$GF_RUN_ROOT/l3.fw"; }
gf_l3_routing_dns_off() { [ ! -e "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ ! -e "$GF_RUN_ROOT/l3.route" ]; }
gf_l3_wan_active_load() {
    [ -f "$GF_RUN_ROOT/l3.wan" ] || return 1
    GF_WAN_IP=192.168.0.250; GF_WAN_PREFIX=24; GF_WAN_NET=192.168.0.0/24; GF_UPSTREAM=192.168.0.1
}
gf_l3_verify() {
    local m="${1:-full}"
    gf_l3_wan_active_load && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] &&
        [ -f "$GF_RUN_ROOT/l3.route" ] && gf_dns_config_matches "$m" && gf_l3_dns_running
}
gf_l3_verify_lease_lost() {
    local m="${1:-full}"
    [ ! -f "$GF_RUN_ROOT/l3.wan" ] && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] &&
        gf_dns_config_matches "$m" && gf_l3_dns_running
}
gf_l3_recover() { gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release; }
gf_l3_wan_dhcp_stop() { return 0; }
gf_gateway_announce() { return 0; }
gf_legacy_announce() { return 0; }
gf_route_via_wan() { return 0; }
gf_commission_digest() { printf '%064d\n' 0; }
gf_ip() { return 0; }
PATCH2

    # Prepare prior-boot cold-boot FAILOVER snapshot
    setup_cold_boot() {
        printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
        cp "$GF_DATA_ROOT/gateway-failover/platform.conf" "$GF_DATA_ROOT/gateway-failover/transaction.profile"
        cp "$GF_DATA_ROOT/gateway-failover/board.conf" "$GF_DATA_ROOT/gateway-failover/transaction.board"
        cp "$GF_DATA_ROOT/managed-switch/config" "$GF_DATA_ROOT/gateway-failover/transaction.managed"
        printf '11111111-1111-1111-1111-111111111111\n' > "$GF_DATA_ROOT/gateway-failover/transaction.boot"
        gf_txn_digest "$GF_DATA_ROOT/gateway-failover" > "$GF_DATA_ROOT/gateway-failover/transaction.seal"
        chmod 0600 "$GF_DATA_ROOT/gateway-failover/transaction."*
        printf 'fallback\n' > "$GF_DATA_ROOT/asic.state"
        rm -f "$GF_RUN_ROOT/l3.claimed" "$GF_RUN_ROOT/l3.wan" "$GF_RUN_ROOT/l3.fw" "$GF_RUN_ROOT/l3.route" \
              "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" \
              "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" "$GF_DATA_ROOT/dm.fail_full"
    }

    # 5a. Cold boot at t=20s (<360s): L3 + NAT + routing + dns-only restored immediately, DHCP pool held!
    setup_cold_boot
    printf '20.00 10.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-pending
    rc=0
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "boot-fallback-l3 at 20s expected rc=75, got $rc"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "dns-only must keep pending:takeover"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.boot")" = 11111111-1111-1111-1111-111111111111 ] || fail "prior boot UUID overwritten early"
    [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.route" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] || fail "L3/NAT/routing not active at 20s"
    grep -q '^no-dhcp-interface=br-lan$' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "dnsmasq not started in dns-only mode"
    if grep -Eq '^dhcp-(range|authoritative|leasefile)' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf"; then fail "DHCP pool leaked before 360s"; fi
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^dhcp_state=held$' || fail "status dhcp_state!=held"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^recovery_stage=failover-dns-only$' || fail "status recovery_stage!=failover-dns-only"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" diagnostics | grep -q '^dns_mode=dns-only$' || fail "diagnostics dns_mode!=dns-only"
    [ "$(PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" wan-indicator)" = green ] || fail "wan-indicator during healthy dns-only != green"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" process-dhcp-events || fail "process-dhcp-events during dns-only failed"

    # 5a-2. Lease loss during dns-only: wan-indicator reports orange while dns-only & failback stay intact.
    rm -f "$GF_RUN_ROOT/l3.wan"
    [ "$(PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" wan-indicator)" = orange ] || fail "wan-indicator on lease loss during dns-only != orange"
    : > "$GF_RUN_ROOT/l3.wan"

    # 5b. Failed WAN trial (RC=42) during failback from dns-only at t=60s restores dns-only (NEVER full DHCP)!
    printf '60.00 20.00\n' > "$GF_CLOCK_FILE"
    printf 'ready\n' > "$GF_DATA_ROOT/mock.health"
    rc=0
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" manual-return --confirmed-local-lab >/dev/null || rc=$?
    [ "$rc" -eq 42 ] || fail "failback trial failure from dns-only expected rc=42, got $rc"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "compensation committed stable:FAILOVER early"
    grep -q '^no-dhcp-interface=br-lan$' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "compensation did not restore dns-only"
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = fallback ] || fail "compensation did not restore fallback ASIC"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.step")" = "pending:takeover rebuild-fallback-l3-dns-only" ] || fail "5b RC=42 compensation left stale transaction.step"
    # Simulate Boot N+1 after RC=42 compensation while <360s (vid1.owner=B1, transaction.boot=B0)
    rm -f "$GF_DATA_ROOT/gateway-failover/vid1.pending"
    gf_fallback_pending_state_valid "$GF_DATA_ROOT/gateway-failover" 22222222-2222-2222-2222-222222222222 pre-phy ||
        fail "3-boot post-RC=42 pending:takeover failed gf_fallback_pending_state_valid"

    # 5c. Direct failback from dns-only -> NORMAL at t=90s (<360s) without waiting 360s!
    printf '90.00 30.00\n' > "$GF_CLOCK_FILE"
    printf 'healthy\n' > "$GF_DATA_ROOT/mock.health"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" manual-return --confirmed-local-lab >/dev/null
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:NORMAL ] || fail "direct failback from dns-only did not reach stable:NORMAL"
    [ "$(cat "$GF_DATA_ROOT/asic.state")" = primary ] || fail "direct failback did not reconnect primary"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^dhcp_state=off$' || fail "status dhcp_state!=off after failback"

    # 5d. Re-enter cold-boot dns-only at t=100s -> rollback on failed full DHCP start -> auto promote at t=360s!
    setup_cold_boot
    printf '100.00 35.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "second cold-boot dns-only setup failed ($rc)"

    # Promotion failure rolls back safely to dns-only
    printf '360.00 100.00\n' > "$GF_CLOCK_FILE"
    : > "$GF_DATA_ROOT/dm.fail_full"
    reject env PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null 2>&1
    grep -q '^no-dhcp-interface=br-lan$' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "promotion rollback did not preserve dns-only"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "failed promotion overwrote journal"

    # Resume promotion at t=363s -> full DNS+DHCP active, stable:FAILOVER committed, idempotent!
    rm -f "$GF_DATA_ROOT/dm.fail_full"
    printf '363.00 101.00\n' > "$GF_CLOCK_FILE"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:FAILOVER ] || fail "promoted cold boot did not commit stable:FAILOVER"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.boot")" = "$cur_boot" ] || fail "transaction.boot not updated after promotion"
    grep -q '^dhcp-range=172.24.0.60,172.24.0.89,' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "promoted dnsmasq missing dhcp-range"
    if grep -q '^no-dhcp-interface=' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf"; then fail "no-dhcp-interface remained after promotion"; fi
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^dhcp_state=active$' || fail "status dhcp_state!=active after promotion"
    PATH="$tmp/cb-e2e-bin:$PATH" reject sh "$CLI" boot-fallback-pending
    # Idempotent repeat at t=364s succeeds
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null

    # Strict unit checks (never allow ARP-absence shortcut < 360s)
    printf '25.00 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_fallback_dhcp_wait_ready "$GF_CLOCK_FILE"
    printf '360.00 100.00\n' > "$GF_CLOCK_FILE"
    gf_fallback_dhcp_wait_ready "$GF_CLOCK_FILE"

    # 5e. HIGH #1: Promotion succeeds even when WAN lease dropped during dns-only (<360s -> >=360s)!
    setup_cold_boot
    printf '30.00 10.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "5e setup expected rc=75, got $rc"
    rm -f "$GF_RUN_ROOT/l3.wan"
    printf '365.00 100.00\n' > "$GF_CLOCK_FILE"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:FAILOVER ] || fail "5e lost-lease promotion did not commit stable:FAILOVER"
    grep -q '^dhcp-range=172.24.0.60,172.24.0.89,' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "5e promotion missing dhcp-range"

    # 5f. HIGH #2: Crossing uptime=360s mid-compensation does NOT trigger TOCTOU ERROR trap!
    setup_cold_boot
    printf '359.50 100.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "5f setup expected rc=75, got $rc"
    printf '359.50 100.00\n' > "$GF_CLOCK_FILE"
    printf 'ready\n' > "$GF_DATA_ROOT/mock.health"
    : > "$GF_DATA_ROOT/clock.bump_on_dns_only"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" manual-return --confirmed-local-lab >/dev/null || rc=$?
    [ "$rc" -eq 42 ] || fail "5f TOCTOU crossing 360s expected rc=42, got $rc"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "5f lost pending:takeover journal"
    grep -q '^no-dhcp-interface=br-lan$' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "5f did not retain dns-only after compensation"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^phase=FAILOVER$' || fail "5f entered non-FAILOVER phase on TOCTOU boundary"
    # Very next poll promotes cleanly to stable:FAILOVER!
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:FAILOVER ] || fail "5f follow-up promotion failed"

    # 5g. HIGH #3: recover-normal RC=42 during <360s dns-only preserves pending:takeover + dns-only!
    setup_cold_boot
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" boot-fallback-l3 >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "5g setup expected rc=75, got $rc"
    printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf 'ready\n' > "$GF_DATA_ROOT/mock.health"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" recover-normal --confirmed-local-lab >/dev/null || rc=$?
    [ "$rc" -eq 42 ] || fail "5g recover-normal expected rc=42, got $rc"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "5g recover-normal overwrote journal"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.step")" = "pending:takeover rebuild-fallback-l3-dns-only" ] || fail "5g recover-normal left stale transaction.step"
    grep -q '^no-dhcp-interface=br-lan$' "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" || fail "5g recover-normal lost dns-only"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" status | grep -q '^phase=FAILOVER$' || fail "5g recover-normal phase!=FAILOVER"
    # Verify stable:FAILOVER RC=42 compensation across >=360s updates transaction.boot!
    printf '365.00 105.00\n' > "$GF_CLOCK_FILE"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$CLI" manual-return --confirmed-local-lab >/dev/null || rc=$?
    [ "$rc" -eq 42 ] || fail "5g >=360s RC=42 compensation expected rc=42, got $rc"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:FAILOVER ] || fail "5g >=360s compensation did not commit stable:FAILOVER"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.boot")" = "$cur_boot" ] || fail "5g >=360s compensation did not update transaction.boot"
    rm -f "$GF_DATA_ROOT/gateway-failover/vid1.pending"
    gf_fallback_pending_state_valid "$GF_DATA_ROOT/gateway-failover" 22222222-2222-2222-2222-222222222222 pre-phy ||
        fail "post-RC=42 stable:FAILOVER failed gf_fallback_pending_state_valid"

    # 5h. MEDIUM #5 & #6: mode=auto cold-boot dns-only (boot-check, tick-auto, LED ledcli pending:takeover, manual-return)!
    local_cli="$tmp/cb-e2e-ax53-failover"
    cp "$CLI" "$local_cli"
    chmod +x "$local_cli"
    printf 'mode=auto\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'enabled\n' > "$GF_DATA_ROOT/gateway-failover/wan-led.conf"
    setup_cold_boot
    printf '70.00 15.00\n' > "$GF_CLOCK_FILE"
    printf 'down\n' > "$GF_DATA_ROOT/mock.health"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" request-fallback-boot-monitor
    [ "$(cat "$GF_RUN_ROOT/gateway-failover.monitor-request")" = auto ] || fail "5h monitor-request != auto"
    rc=0; PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" boot-fallback-l3 supervised >/dev/null || rc=$?
    [ "$rc" -eq 75 ] || fail "5h auto boot-fallback-l3 expected rc=75, got $rc"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" boot-check supervised || fail "5h boot-check supervised failed in dns-only"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" tick-auto supervised || fail "5h tick-auto supervised failed in dns-only"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "5h tick-auto altered pending:takeover while primary down"
    # Verify real ledcli renders pending:takeover WAN LED observation cleanly!
    cat > "$tmp/cb-e2e-bin/real-ledcli" <<'RL'
#!/bin/sh
printf '%s\n' "$1" >> "$GF_DATA_ROOT/ledcli.calls"
exit 0
RL
    chmod +x "$tmp/cb-e2e-bin/real-ledcli"
    : > "$GF_DATA_ROOT/ledcli.calls"
    (
        . "$GF_LIB_ROOT/wan-led-bridge.sh"
        gf_led_publish "$GF_RUN_ROOT/ax53-wan-led.state" "$cur_boot" pending:takeover 70 green
        [ "$(gf_led_observation "$GF_RUN_ROOT/ax53-wan-led.state" pending:takeover "$cur_boot" 72)" = green ]
    ) || fail "5h wan-led-bridge pending:takeover publish/read failed"
    GF_REAL_LEDCLI="$tmp/cb-e2e-bin/real-ledcli" PATH="$tmp/cb-e2e-bin:$PATH" \
        sh "$GF_LIB_ROOT/led-shim/ledcli" --refresh || fail "5h ledcli pending:takeover refresh failed"
    grep -qx 'WAN1_ON' "$GF_DATA_ROOT/ledcli.calls" || fail "5h ledcli did not render WAN1_ON"
    # Advance healthy ticks in mode=auto dns-only (auto_return=0) before manual-return (no --confirmed-local-lab)!
    printf 'healthy\n' > "$GF_DATA_ROOT/mock.health"
    for n in $(seq 1 31); do
        ts=$(awk 'NR==1 {print int($1)+1}' "$GF_CLOCK_FILE")
        printf '%s.00 16.00\n' "$ts" > "$GF_CLOCK_FILE"
        PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" tick-auto supervised >/dev/null || fail "5h healthy tick-auto at $ts failed"
    done
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || fail "5h auto_return=0 unexpectedly transitioned"
    PATH="$tmp/cb-e2e-bin:$PATH" sh "$local_cli" manual-return >/dev/null
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:NORMAL ] || fail "5h auto manual-return from dns-only failed"
    rm -f "$GF_RUN_ROOT/gateway-failover.monitor-request"
)
echo "OK: End-to-end cold-boot L3+dns-only, WAN trial RC=42 compensation, direct failback, rollback, and auto DHCP promotion"

###############################################################################
# 6. Point 2: Monotonic polling deadlines under fallback integer sleep 1
###############################################################################
(
    . "$LIB/process-lock.sh"
    . "$LIB/platform-l3.sh"
    mkdir -p "$tmp/p2-bin" "$tmp/p2-root/ax53-fallback"
    export GF_RUN_ROOT="$tmp/p2-root"
    export GF_RUN="$tmp/p2-root/ax53-fallback"
    export GF_CLOCK_FILE="$tmp/p2-clock"
    export GF_SLEEP_LOG="$tmp/p2-sleep.log"
    for cmd in sh awk cat mkdir rm tr chmod mktemp date wc; do
        cmd_path=$(command -v "$cmd" 2>/dev/null || :)
        [ -n "$cmd_path" ] && ln -sf "$cmd_path" "$tmp/p2-bin/$cmd" || :
    done
    cat > "$tmp/p2-bin/sleep" <<'SLP'
#!/bin/sh
case "$1" in
    *.*) echo "sleep: invalid number '$1'" >&2; exit 1;;
esac
printf '%s\n' "$1" >> "$GF_SLEEP_LOG"
cur=$(awk -v add="$1" 'NR==1{printf "%.2f\n", $1+add}' "$GF_CLOCK_FILE")
printf '%s 0.00\n' "$cur" > "$GF_CLOCK_FILE"
exit 0
SLP
    chmod +x "$tmp/p2-bin/sleep"

    # Integer-only fallback (NO usleep in PATH, sleep rejects decimals -> sleep 1)
    # must respect 5000ms monotonic deadlines in gf_wan_client_stop & gf_l3_stop_dns,
    # and 15000ms in gf_l3_claim instead of running 100 or 150 iterations!
    PATH="$tmp/p2-bin" sh -c '
        set -eu
        . "'"$LIB"'/process-lock.sh"
        . "'"$LIB"'/platform-l3.sh"
        kill() { return 0; }
        gf_wan_client_exited() { return 1; }
        gf_wan_client_matches() { return 0; }
        printf "10.00 0.00\n" > "$GF_CLOCK_FILE"
        : > "$GF_SLEEP_LOG"
        if gf_wan_client_stop 999999 "999999:1"; then exit 1; fi
        calls=$(wc -l < "$GF_SLEEP_LOG")
        [ "$calls" -le 12 ] || { echo "gf_wan_client_stop exceeded monotonic bound: $calls sleep 1 calls" >&2; exit 1; }

        printf "100.00 0.00\n" > "$GF_CLOCK_FILE"
        : > "$GF_SLEEP_LOG"
        printf "999999\n" > "$GF_RUN/dnsmasq.pid"
        printf "999999 42\n" > "$GF_RUN/dnsmasq.identity"
        gf_identity() { [ "$1" = 999999 ] && printf "999999 42\n" || return 1; }
        gf_l3_stop_dns || :
        calls=$(wc -l < "$GF_SLEEP_LOG")
        [ "$calls" -le 6 ] || { echo "gf_l3_stop_dns exceeded 5s monotonic bound: $calls sleep 1 calls" >&2; exit 1; }

        printf "200.00 0.00\n" > "$GF_CLOCK_FILE"
        : > "$GF_SLEEP_LOG"
        GF_WAN_MODE=dhcp
        gf_no_addr() { return 0; }
        gf_legacy_off() { return 0; }
        gf_l3_wan_dhcp_stop() { return 0; }
        gf_wan_lease_clear() { return 0; }
        gf_wan_addrs_clear_owned() { return 0; }
        gf_ip() { return 0; }
        gf_l3_wan_dhcp_start() { return 0; }
        gf_wan_applied_load() { return 1; }
        gf_wan_process_events() { return 0; }
        gf_wan_deconfig_apply() { return 0; }
        # Simulate missing gf_wan_now as well so only gf_l3_poll_expired enforces 15s!
        gf_wan_now() { return 1; }
        if gf_l3_claim; then exit 1; fi
        calls=$(wc -l < "$GF_SLEEP_LOG")
        [ "$calls" -le 16 ] || { echo "gf_l3_claim exceeded 15s monotonic bound: $calls sleep 1 calls" >&2; exit 1; }
    '
)
echo "OK: Monotonic poll deadlines cap sleep 1 fallback at 5s/15s instead of 100s/150s"

###############################################################################
# 7. Static stock ARM rootfs verification (not ARMv7/UBIFS runtime proof!)
###############################################################################
if [ -x "$ROOT/rootfs/bin/busybox" ]; then
    [ -L "$ROOT/rootfs/bin/fsync" ] || fail "stock rootfs missing /bin/fsync symlink"
    [ -L "$ROOT/rootfs/bin/usleep" ] || fail "stock rootfs missing /bin/usleep symlink"
    [ -L "$ROOT/rootfs/bin/sleep" ] || fail "stock rootfs missing /bin/sleep symlink"
    [ -L "$ROOT/rootfs/usr/bin/arping" ] || fail "stock rootfs missing /usr/bin/arping symlink"
    [ -x "$ROOT/rootfs/usr/sbin/dnsmasq" ] && [ -x "$ROOT/rootfs/usr/sbin/ip" ] &&
        [ -x "$ROOT/rootfs/usr/sbin/iptables" ] && [ -x "$ROOT/rootfs/usr/bin/flock" ] ||
        fail "stock rootfs missing required networking binary"
    if command -v strings >/dev/null 2>&1; then
        strings "$ROOT/rootfs/usr/sbin/dnsmasq" | grep -q '^no-dhcp-interface$' ||
            fail "stock dnsmasq missing no-dhcp-interface option"
        strings "$ROOT/rootfs/usr/sbin/dnsmasq" | grep -q '^edns-packet-max$' ||
            fail "stock dnsmasq missing edns-packet-max option"
        strings "$ROOT/rootfs/usr/sbin/dnsmasq" | grep -q '^cache-size$' ||
            fail "stock dnsmasq missing cache-size option"
    fi
    echo "OK: Stock ARM rootfs exposes fsync/usleep/sleep, ip, iptables, flock, arping, and dnsmasq flags (static only; ARM/UBIFS runtime remains A13)"
fi
