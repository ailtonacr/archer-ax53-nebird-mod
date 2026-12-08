# RTL8367S candidate primitives. Call only under exclusive vendor/custom
# ownership, with the transition journal synced and a qualified readback.
# Callbacks rtl_write NODE ... and rtl_verify MODE CONTROL must be supplied
# by the board platform. No reset/init (would transiently erase fencing).
rtl_pre_verify() {
    if command -v rtl_verify_pre >/dev/null 2>&1; then
        rtl_verify_pre "$1" "$2"
    else
        rtl_verify "$1" "$2"
    fi
}
_rtl_emit_batch() {
    if command -v rtl_write_batch >/dev/null 2>&1; then
        rtl_write_batch "$@"
        return $?
    fi
    while [ "$#" -ge 2 ]; do
        # Word-split matches rtl_write "$node" arg... convention cleanly.
        # shellcheck disable=SC2086
        rtl_write "$1" $2 || return 1
        shift 2
    done
}
rtl_fence() {
    local control="$1"
    gf_layout fenced "$control" >/dev/null || return 1
    rtl_pre_verify primary "$control" || return 1
    # Group ONLY W1+W2 (all 4 subsets are recognized isolated layouts: primary,
    # wan-fenced, wan-test-pvid, lan-fenced), verify lan-fenced live, then write PVID.
    _rtl_emit_batch \
        vlan "set 4094 1 1" \
        vlan "set 2 65564 28" || return 1
    rtl_verify lan-fenced "$control" || return 1
    rtl_write port pvid set 1 "$control" 0 || return 1
    rtl_verify fenced "$control"
}
rtl_enable_local_wan() {
    local control="$1"
    gf_layout fallback "$control" >/dev/null || return 1
    rtl_pre_verify fenced "$control" || return 1
    rtl_write vlan set 4094 65537 1 || return 1
    rtl_verify fallback "$control"
}
rtl_disable_local_wan() {
    local control="$1"
    gf_layout fenced "$control" >/dev/null || return 1
    rtl_pre_verify fallback "$control" || return 1
    rtl_write vlan set 4094 1 1 || return 1
    rtl_verify fenced "$control"
}
rtl_open_wan_test() {
    local control="$1"
    gf_layout wan-test "$control" >/dev/null || return 1
    rtl_pre_verify fenced "$control" || return 1
    rtl_write vlan set 4094 3 1 || return 1
    rtl_verify wan-test "$control"
}
rtl_close_wan_test() {
    local control="$1"
    gf_layout fenced "$control" >/dev/null || return 1
    rtl_pre_verify wan-test "$control" || return 1
    rtl_write vlan set 4094 1 1 || return 1
    rtl_verify fenced "$control"
}
rtl_reconnect() {
    local control="$1"
    gf_layout primary "$control" >/dev/null || return 1
    rtl_pre_verify wan-test "$control" || return 1
    # Local services must already be off; verify PVID1=2 on hardware BEFORE
    # reconnecting LAN VID2 so silent PVID write failure cannot cause split-brain.
    rtl_write port pvid set 1 2 0 || return 1
    rtl_verify wan-test-pvid "$control" || return 1
    rtl_write vlan set 2 65566 28 || return 1
    rtl_verify primary "$control"
}

# Recover only recognized, fully read-back intermediate layouts. Caller
# must prove local L3 off and journal/profile ownership before invoking.
# No writes to an unknown layout and no automatic production reconnection.
rtl_normalize_fence() {
    local control="$1" state
    ! command -v rtl_invalidate_asic >/dev/null 2>&1 || rtl_invalidate_asic
    if command -v rtl_classify >/dev/null 2>&1; then
        state=$(rtl_classify "$control") || return 1
        case "$state" in
            fenced) return 0;;
            wan-test-pvid)
                rtl_write vlan set 4094 1 1 && rtl_verify lan-fenced "$control" &&
                    rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control";;
            wan-fenced)
                rtl_write vlan set 2 65564 28 && rtl_verify lan-fenced "$control" &&
                    rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control";;
            lan-fenced)
                rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control";;
            *) return 1;;
        esac
        return $?
    fi
    if rtl_verify fenced "$control"; then return 0; fi
    if rtl_verify wan-test-pvid "$control"; then
        rtl_write vlan set 4094 1 1 && rtl_verify lan-fenced "$control" &&
            rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control"
        return $?
    fi
    if rtl_verify wan-fenced "$control"; then
        rtl_write vlan set 2 65564 28 && rtl_verify lan-fenced "$control" &&
            rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control"
        return $?
    fi
    rtl_verify lan-fenced "$control" || return 1
    rtl_write port pvid set 1 "$control" 0 && rtl_verify fenced "$control"
}
