# Ordered transaction contract. Platform owns actual hardware readback and L3.
# Every step is synchronous, idempotent and must return success only after
# checking its postcondition. Never reconnect production VLANs on failure.
if ! command -v gf_mono_now >/dev/null 2>&1 && [ -r "${GF_LIB_ROOT:-/usr/lib/gateway-failover}/telemetry.sh" ]; then
    . "${GF_LIB_ROOT:-/usr/lib/gateway-failover}/telemetry.sh"
fi
gf_step_now() {
    if command -v gf_mono_now_safe >/dev/null 2>&1; then
        gf_mono_now_safe
    else
        awk 'NR==1&&$1~/^[0-9]+([.][0-9]+)?$/{print $1;exit}' "${GF_CLOCK_FILE:-/proc/uptime}" 2>/dev/null || echo 0
    fi
}
gf_step_diff_ms() {
    if command -v gf_mono_diff_ms >/dev/null 2>&1; then
        gf_mono_diff_ms "$1" "$2"
    else
        LC_ALL=C awk -v t0="$1" -v t1="$2" 'BEGIN{d=(t1-t0)*1000;if(d<0)d=0;printf "%.0f\n",d+0.5}' </dev/null 2>/dev/null || echo 0
    fi
}
gf_step() {
    local op="$1" step="$2" t0 t1 dt_ms dt phase rc=0
    t0=$(gf_step_now)
    platform "$step" || rc=$?
    t1=$(gf_step_now)
    dt_ms=$(gf_step_diff_ms "$t0" "$t1")
    if command -v gf_step_phase >/dev/null 2>&1; then
        phase=$(gf_step_phase "$op" "$step")
        gf_telemetry_phase_add "$phase" "$dt_ms"
        case "$op:$step" in
            takeover:fence-primary) GF_TM_SEEN_FENCE=1;;
            return:release-gateway) GF_TM_SEEN_RELEASE=1;;
        esac
        gf_telemetry_emit "$op" "$phase" "$step" "$rc" "$dt_ms"
    fi
    if [ "$rc" -ne 0 ]; then
        dt=$((dt_ms / 1000))
        printf 'transition_diag op=%s step=%s rc=%s elapsed_s=%s elapsed_ms=%s\n' "$op" "$step" "$rc" "$dt" "$dt_ms" >&2
        logger -t ax53-failover "transition_diag op=$op step=$step rc=$rc elapsed_s=$dt elapsed_ms=$dt_ms" 2>/dev/null || :
    fi
    return "$rc"
}
gf_txn_begin_telemetry() {
    if command -v gf_telemetry_phase_reset >/dev/null 2>&1; then
        gf_telemetry_phase_reset
    fi
}
gf_txn_end_telemetry() {
    local rc="$1"
    if command -v gf_telemetry_phases_save >/dev/null 2>&1; then
        gf_telemetry_phases_save
    fi
    return "$rc"
}
gf_takeover() {
    gf_txn_begin_telemetry
    gf_step takeover primary-layout || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover local-services-off || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover snapshot-profile || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover prepare-firewall || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover fence-primary || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover verify-fenced || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover enable-local-wan || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover verify-fenced || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover claim-gateway || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover start-routing || { gf_txn_end_telemetry 1; return 1; }
    gf_step takeover start-dns-dhcp || { gf_txn_end_telemetry 1; return 1; }
    gf_verify_takeover || { gf_txn_end_telemetry 1; return 1; }
    gf_txn_end_telemetry 0
}
gf_verify_takeover() {
    gf_step verify-takeover verify-fenced && gf_step verify-takeover verify-local-gateway
}
gf_return() {
    gf_txn_begin_telemetry
    gf_step return verify-fenced && gf_step return verify-return-source || { gf_txn_end_telemetry 1; return 1; }
    gf_step return primary-ready-isolated || { gf_txn_end_telemetry 1; return 1; }
    gf_step return stop-dns-dhcp || { gf_txn_end_telemetry 1; return 1; }
    gf_step return stop-routing || { gf_txn_end_telemetry 1; return 1; }
    gf_step return disable-local-wan || { gf_txn_end_telemetry 1; return 1; }
    gf_step return release-gateway || { gf_txn_end_telemetry 1; return 1; }
    gf_step return local-services-off || { gf_txn_end_telemetry 1; return 1; }
    gf_step return verify-fenced || { gf_txn_end_telemetry 1; return 1; }
    local rc=0
    gf_finish_return || rc=$?
    gf_txn_end_telemetry "$rc"
}
gf_verify_return() {
    gf_step verify-return local-services-off && gf_step verify-return primary-layout
}

# Explicit recovery, not automatic retry. Requires already verified fencing
# and independent ownership of every candidate resource being removed.
gf_recover_isolated() {
    gf_txn_begin_telemetry
    gf_step recover-isolated normalize-fence || { gf_txn_end_telemetry 1; return 1; }
    gf_step recover-isolated close-wan-test-if-open || { gf_txn_end_telemetry 1; return 1; }
    gf_step recover-isolated verify-fenced || { gf_txn_end_telemetry 1; return 1; }
    gf_step recover-isolated recover-local-wan || { gf_txn_end_telemetry 1; return 1; }
    gf_step recover-isolated recover-l3 || { gf_txn_end_telemetry 1; return 1; }
    gf_verify_isolated || { gf_txn_end_telemetry 1; return 1; }
    gf_txn_end_telemetry 0
}
gf_verify_isolated() {
    gf_step verify-isolated local-services-off && gf_step verify-isolated verify-isolated-layout
}
gf_recover_primary() {
    gf_txn_begin_telemetry
    gf_verify_isolated || { gf_txn_end_telemetry 1; return 1; }
    gf_step recover-primary primary-ready-isolated || { gf_txn_end_telemetry 1; return 1; }
    local rc=0
    gf_finish_return || rc=$?
    gf_txn_end_telemetry "$rc"
}

# WAN trial cannot expose the production LAN until health is verified.
# Any failed trial/reconnect command can have partially applied a write.
# Re-establish fencing from independent readback before restoring services.
gf_finish_return() {
    if ! gf_step finish-return open-primary-wan-test ||
        ! gf_step finish-return verify-primary-wan ||
        ! gf_step finish-return reconnect-primary ||
        ! gf_verify_return ||
        ! gf_step finish-return verify-primary-forwarding; then
        gf_step compensate recover-return-fence || return 1
        gf_restore_fallback || return 1
        return 42
    fi
    return 0
}

gf_restore_fallback() {
    gf_step restore-fallback verify-isolated-layout || return 1
    gf_step restore-fallback local-services-off || return 1
    gf_step restore-fallback restore-firewall || return 1
    gf_step restore-fallback restore-local-wan || return 1
    gf_step restore-fallback restore-gateway || return 1
    gf_step restore-fallback restore-routing || return 1
    gf_step restore-fallback restore-dns-dhcp || return 1
    gf_verify_takeover
}
