# Ordered transaction contract. Platform owns actual hardware readback and L3.
# Every step is synchronous, idempotent and must return success only after
# checking its postcondition. Never reconnect production VLANs on failure.
gf_step_now() {
    awk 'NR==1&&$1~/^[0-9]+([.][0-9]+)?$/{sub(/[.].*/,"",$1);print $1;exit}' "${GF_CLOCK_FILE:-/proc/uptime}" 2>/dev/null || echo 0
}
gf_step() {
    local op="$1" step="$2" t0 t1 dt rc=0
    t0=$(gf_step_now)
    platform "$step" || rc=$?
    if [ "$rc" -ne 0 ]; then
        t1=$(gf_step_now)
        dt=$((t1 - t0))
        [ "$dt" -ge 0 ] || dt=0
        printf 'transition_diag op=%s step=%s rc=%s elapsed_s=%s\n' "$op" "$step" "$rc" "$dt" >&2
        logger -t ax53-failover "transition_diag op=$op step=$step rc=$rc elapsed_s=$dt" 2>/dev/null || :
    fi
    return "$rc"
}
gf_takeover() {
    gf_step takeover primary-layout || return 1
    gf_step takeover local-services-off || return 1
    gf_step takeover snapshot-profile || return 1
    gf_step takeover fence-primary || return 1
    gf_step takeover verify-fenced || return 1
    gf_step takeover prepare-firewall || return 1
    gf_step takeover enable-local-wan || return 1
    gf_step takeover verify-fenced || return 1
    gf_step takeover claim-gateway || return 1
    gf_step takeover start-routing || return 1
    gf_step takeover start-dns-dhcp || return 1
    gf_verify_takeover
}
gf_verify_takeover() {
    gf_step verify-takeover verify-fenced && gf_step verify-takeover verify-local-gateway
}
gf_return() {
    gf_step return verify-fenced && gf_step return verify-return-source || return 1
    gf_step return primary-ready-isolated || return 1
    gf_step return stop-dns-dhcp || return 1
    gf_step return stop-routing || return 1
    gf_step return disable-local-wan || return 1
    gf_step return release-gateway || return 1
    gf_step return local-services-off || return 1
    gf_step return verify-fenced || return 1
    gf_finish_return
}
gf_verify_return() {
    gf_step verify-return local-services-off && gf_step verify-return primary-layout
}

# Explicit recovery, not automatic retry. Requires already verified fencing
# and independent ownership of every candidate resource being removed.
gf_recover_isolated() {
    gf_step recover-isolated normalize-fence || return 1
    gf_step recover-isolated close-wan-test-if-open || return 1
    gf_step recover-isolated verify-fenced || return 1
    gf_step recover-isolated recover-local-wan || return 1
    gf_step recover-isolated recover-l3 || return 1
    gf_verify_isolated
}
gf_verify_isolated() {
    gf_step verify-isolated local-services-off && gf_step verify-isolated verify-isolated-layout
}
gf_recover_primary() {
    gf_verify_isolated || return 1
    gf_step recover-primary primary-ready-isolated || return 1
    gf_finish_return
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
