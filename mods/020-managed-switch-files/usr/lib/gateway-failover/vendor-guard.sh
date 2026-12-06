# Source-only policy and writer leases. A lease records actual process identity.
# Existing binary writers still need physical qualification; no false exclusivity.
ax53_vendor_policy_allows() {
    local data="${GF_DATA_ROOT:-/tp_data}/gateway-failover"
    local run="${GF_RUN_ROOT:-/var/run}" mode journal
    [ ! -e "$run/gateway-failover.arm.pending" ] && [ ! -L "$run/gateway-failover.arm.pending" ] &&
        [ ! -e "$data/control.pending" ] && [ ! -L "$data/control.pending" ] || return 1
    . "${GF_LIB_ROOT:-/usr/lib/gateway-failover}/process-lock.sh" || return 1
    gf_journal_normal_or_absent "$data/journal" || return 1
    if [ -f "$data/config" ]; then
        mode=$(sed -n 's/^mode=//p' "$data/config") || return 1
        case "$mode" in disabled|observe) ;; *) return 1;; esac
    fi
    return 0
}
ax53_vendor_vlan_allowed() {
    local data="${GF_DATA_ROOT:-/tp_data}/gateway-failover"
    [ ! -e "$data/control.profile" ] || return 1
    ax53_vendor_allowed && [ ! -e "$data/control.profile" ]
}
ax53_vendor_managed_active() {
    local managed="${GF_DATA_ROOT:-/tp_data}/managed-switch/config"
    [ -f "$managed" ] && grep -Eq '^enabled=(1|"1")$' "$managed"
}
ax53_vendor_allowed() {
    local lib="${GF_LIB_ROOT:-/usr/lib/gateway-failover}" run="${GF_RUN_ROOT:-/var/run}"
    local identity pid start lease
    ax53_vendor_policy_allows || return 1
    ax53_vendor_managed_active || return 0
    # Unit tests source this file from the repository; installed code uses
    # the fixed rootfs library. If unavailable, fail rather than mutate.
    . "$lib/process-lock.sh" || return 1
    identity=$(gf_identity "$$") || return 1
    set -- $identity
    [ "$#" -eq 2 ] || return 1
    pid=$1; start=$2
    mkdir -p "$run/gateway-failover.vendor" || return 1
    lease="$run/gateway-failover.vendor/$pid.$start"
    # mkdir is atomic, including repeated nested calls in the same process.
    [ -d "$lease" ] || mkdir "$lease" || return 1
    # Close the arm race: a writer arriving after the freeze cannot enter.
    ax53_vendor_policy_allows
}
ax53_vendor_quiescent() {
    local run="${GF_RUN_ROOT:-/var/run}" dir pid start current
    for dir in "$run/gateway-failover.vendor/"*; do
        [ -e "$dir" ] || continue
        [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
        pid=${dir##*/};start=${pid#*.};pid=${pid%%.*}
        case "$pid:$start" in *[!0-9:]*|:*|*:) return 1;; esac
        if current=$(gf_proc_start "$pid"); then
            [ "$current" != "$start" ] || return 1
        elif [ -d "/proc/$pid" ]; then return 1
        fi
    done
}
