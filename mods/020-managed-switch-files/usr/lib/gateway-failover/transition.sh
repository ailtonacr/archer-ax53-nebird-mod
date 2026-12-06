# Ordered transaction contract. Platform owns actual hardware readback and L3.
# Every step is synchronous, idempotent and must return success only after
# checking its postcondition. Never reconnect production VLANs on failure.
gf_takeover() {
    platform primary-layout || return 1
    platform local-services-off || return 1
    platform snapshot-profile || return 1
    platform fence-primary || return 1
    platform verify-fenced || return 1
    platform prepare-firewall || return 1
    platform enable-local-wan || return 1
    platform verify-fenced || return 1
    platform claim-gateway || return 1
    platform start-routing || return 1
    platform start-dns-dhcp || return 1
    gf_verify_takeover
}
gf_verify_takeover() {
    platform verify-fenced && platform verify-local-gateway
}
gf_return() {
    gf_verify_takeover || return 1
    platform primary-ready-isolated || return 1
    platform stop-dns-dhcp || return 1
    platform stop-routing || return 1
    platform disable-local-wan || return 1
    platform release-gateway || return 1
    platform local-services-off || return 1
    platform verify-fenced || return 1
    gf_finish_return
}
gf_verify_return() {
    platform local-services-off && platform primary-layout
}

# Explicit recovery, not automatic retry. Requires already verified fencing
# and independent ownership of every candidate resource being removed.
gf_recover_isolated() {
    platform normalize-fence || return 1
    platform close-wan-test-if-open || return 1
    platform verify-fenced || return 1
    platform recover-local-wan || return 1
    platform recover-l3 || return 1
    gf_verify_isolated
}
gf_verify_isolated() {
    platform local-services-off && platform verify-isolated-layout
}
gf_recover_primary() {
    gf_verify_isolated || return 1
    platform primary-ready-isolated || return 1
    gf_finish_return
}

# WAN trial cannot expose the production LAN until health is verified.
gf_finish_return() {
    platform open-primary-wan-test || return 1
    if ! platform verify-primary-wan; then
        platform close-primary-wan-test || return 1
        # The primary LAN is still fenced. Restore the previous gateway
        # under the same pending:return journal, never reconnect blindly.
        gf_restore_fallback || return 1
        return 42
    fi
    # The reconnect write or its postcondition may fail halfway through.
    # Compensate only from a freshly recognized, fenced/no-L3 layout.
    # An ambiguous result retains pending:return for explicit recovery.
    if ! platform reconnect-primary || ! gf_verify_return || ! platform verify-primary-forwarding; then
        platform recover-return-fence || return 1
        gf_restore_fallback || return 1
        return 42
    fi
}

gf_restore_fallback() {
    platform verify-isolated-layout || return 1
    platform local-services-off || return 1
    platform restore-firewall || return 1
    platform restore-local-wan || return 1
    platform restore-gateway || return 1
    platform restore-routing || return 1
    platform restore-dns-dhcp || return 1
    gf_verify_takeover
}
