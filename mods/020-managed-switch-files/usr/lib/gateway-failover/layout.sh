# Reference RTL8367S VLAN membership plans, fixed stock VIDs and LAN1.
# control_vid is deliberately supplied by a qualified platform, not assigned
# here: the VLAN must be reserved on the AX53, Proxmox and OpenWrt.
# Format: VID membership-mask untagged-mask. CPU16 is always tagged.
gf_layout() {
    local mode="$1" control="$2"
    case "$control" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#control}" -le 4 ] && [ "$control" -ge 1 ] && [ "$control" -le 4094 ] || return 1
    [ "$control" -ge 6 ] && [ "$control" -le 4093 ] || return 1
    case "$mode" in
        primary)
            printf '%s\n' '4094 3 1' '2 65566 28';;
        fenced)
            # WAN disconnected from CPU and trunk; LAN1 isolated from LAN.
            printf '%s\n' '4094 1 1' '2 65564 28';;
        wan-test)
            printf '%s\n' '4094 3 1' '2 65564 28';;
        fallback)
            # WAN joins CPU; LAN1 remains excluded from both production VLANs.
            printf '%s\n' '4094 65537 1' '2 65564 28';;
        *) return 1;;
    esac
    printf '%s 65538 0\n' "$control"
}

# Derive one setter argument list from a known layout, never from arbitrary
# driver output. Keep physical state verification independent of this plan.
gf_layout_vlan_command() {
    local mode="$1" control="$2" vid="$3" rows
    rows=$(gf_layout "$mode" "$control") || return 1
    printf '%s\n' "$rows" | awk -v vid="$vid" '
        $1==vid && NF==3 {n++;row="set " $1 " " $2 " " $3}
        END{if(n!=1)exit 1;print row}'
}

gf_layout_trunk_pvid() {
    local mode="$1" control="$2"
    gf_layout "$mode" "$control" >/dev/null || return 1
    case "$mode" in
        primary) printf '%s\n' 2;;
        fenced|fallback|wan-test) printf '%s\n' "$control";;
        *) return 1;;
    esac
}
