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
# Parse canonical VLAN commands without shell expansion or losing callback
# state in a subshell. This preserves the sourceable adapter contract.
rtl_emit_vlan_command() {
    local cmd="$1" verb vid members untag extra field
    read -r verb vid members untag extra <<EOF
$cmd
EOF
    [ "$verb" = set ] && [ -z "$extra" ] &&
        [ "$cmd" = "set $vid $members $untag" ] || return 1
    for field in "$vid" "$members" "$untag"; do
        case "$field" in ''|*[!0-9]*) return 1;; esac
    done
    rtl_write vlan set "$vid" "$members" "$untag"
}

_rtl_emit_batch() {
    [ "$#" -eq 4 ] && [ "$1" = vlan ] && [ "$3" = vlan ] || return 1
    if command -v rtl_write_batch >/dev/null 2>&1; then
        rtl_write_batch "$@"
        return $?
    fi
    rtl_emit_vlan_command "$2" && rtl_emit_vlan_command "$4"
}

rtl_layout_vlan() {
    local cmd
    cmd=$(gf_layout_vlan_command "$1" "$2" "$3") || return 1
    rtl_emit_vlan_command "$cmd"
}

rtl_layout_trunk() {
    local pvid
    pvid=$(gf_layout_trunk_pvid "$1" "$2") || return 1
    rtl_write port pvid set 1 "$pvid" 0
}

rtl_fence() {
    local control="$1" wan lan
    wan=$(gf_layout_vlan_command fenced "$control" 4094) || return 1
    lan=$(gf_layout_vlan_command fenced "$control" 2) || return 1
    rtl_pre_verify primary "$control" || return 1
    # Only the existing W1/W2 group is permitted; verify the intermediate
    # LAN-fenced state before changing the trunk PVID.
    _rtl_emit_batch vlan "$wan" vlan "$lan" || return 1
    rtl_verify lan-fenced "$control" || return 1
    rtl_layout_trunk fenced "$control" || return 1
    rtl_verify fenced "$control"
}

rtl_vlan_transition() {
    local source="$1" target="$2" control="$3"
    case "$source:$target" in
        fenced:fallback|fallback:fenced|fenced:wan-test|wan-test:fenced) ;;
        *) return 1;;
    esac
    rtl_pre_verify "$source" "$control" &&
        rtl_layout_vlan "$target" "$control" 4094 &&
        rtl_verify "$target" "$control"
}

rtl_enable_local_wan() { rtl_vlan_transition fenced fallback "$1"; }
rtl_disable_local_wan() { rtl_vlan_transition fallback fenced "$1"; }
rtl_open_wan_test() { rtl_vlan_transition fenced wan-test "$1"; }
rtl_close_wan_test() { rtl_vlan_transition wan-test fenced "$1"; }

rtl_reconnect() {
    local control="$1"
    rtl_pre_verify wan-test "$control" || return 1
    rtl_layout_trunk primary "$control" || return 1
    rtl_verify wan-test-pvid "$control" || return 1
    rtl_layout_vlan primary "$control" 2 || return 1
    rtl_verify primary "$control"
}

# Recover only recognized intermediate layouts. The fallback reader for
# older adapters performs the same ordered comparisons as before.
rtl_fence_source() {
    local control="$1" state
    if command -v rtl_classify >/dev/null 2>&1; then
        rtl_classify "$control"
        return $?
    fi
    for state in fenced wan-test-pvid wan-fenced lan-fenced; do
        if rtl_verify "$state" "$control"; then
            printf '%s\n' "$state"
            return 0
        fi
    done
    return 1
}

rtl_normalize_fence() {
    local control="$1" state
    ! command -v rtl_invalidate_asic >/dev/null 2>&1 || rtl_invalidate_asic
    state=$(rtl_fence_source "$control") || return 1
    case "$state" in
        fenced) return 0;;
        wan-test-pvid)
            rtl_layout_vlan fenced "$control" 4094 &&
                rtl_verify lan-fenced "$control" || return 1;;
        wan-fenced)
            rtl_layout_vlan fenced "$control" 2 &&
                rtl_verify lan-fenced "$control" || return 1;;
        lan-fenced) ;;
        *) return 1;;
    esac
    rtl_layout_trunk fenced "$control" && rtl_verify fenced "$control"
}
