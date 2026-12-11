# Source-only policy and writer leases. A lease records actual process identity.
# Existing binary writers still need physical qualification; no false exclusivity.
ax53_vendor_policy_allows() {
    local data="${GF_DATA_ROOT:-/tp_data}/gateway-failover"
    local run="${GF_RUN_ROOT:-/var/run}" mode journal
    [ ! -e "$run/ax53-lock-recovery.lock" ] && [ ! -L "$run/ax53-lock-recovery.lock" ] &&
        [ ! -e "$run/gateway-failover.arm.pending" ] && [ ! -L "$run/gateway-failover.arm.pending" ] &&
        [ ! -e "$data/control.pending" ] && [ ! -L "$data/control.pending" ] &&
        [ ! -e "$data/vid1.pending" ] && [ ! -L "$data/vid1.pending" ] &&
        [ ! -e "$data/control-boot.intent" ] && [ ! -L "$data/control-boot.intent" ] || return 1
    # A disarmed boot recovery has durable intent even after the owner is
    # archived. Keep stock writers fenced until verified baseline publication.
    local switch_pending="$data/../managed-switch/transition.pending" switch_intent
    [ ! -L "$switch_pending" ] || return 1
    if [ -e "$switch_pending" ]; then
        [ -f "$switch_pending" ] && [ "$(wc -c < "$switch_pending")" -le 128 ] || return 1
        switch_intent=$(cat "$switch_pending") || return 1
        case "$switch_intent" in boot-reconcile:*|apply-boot:*) return 1;; esac
    fi
    . "${GF_LIB_ROOT:-/usr/lib/gateway-failover}/process-lock.sh" || return 1
    gf_journal_normal_or_absent "$data/journal" || return 1
    [ ! -L "$data/config" ] || return 1
    if [ -e "$data/config" ]; then
        [ -f "$data/config" ] || return 1
        mode=$(gf_controller_policy_mode "$data/config") || return 1
        case "$mode" in disabled|observe) ;; *) return 1;; esac
    fi
    return 0
}
# Narrow pre-PHY boot gate allowing ONLY stock netifd to create base Linux
# interfaces (br-lan, eth1.4094) during an armed FAILOVER/interrupted cold
# boot BEFORE S99managed-switch and S99zphyport run. All other stock services,
# runtime network commands, ASIC writers and iface hotplugs remain blocked.
ax53_vendor_fallback_netifd_boot_allowed() {
    local data="${GF_DATA_ROOT:-/tp_data}/gateway-failover"
    local lib="${GF_LIB_ROOT:-/usr/lib/gateway-failover}"
    local run="${GF_RUN_ROOT:-/var/run}" mode current ready f
    [ "$(ax53_vendor_managed_state)" = active ] || return 1
    for f in "$run/ax53-lock-recovery.lock" "$run/gateway-failover.arm.pending" \
        "$run/gateway-failover.monitor-request" "$run/gateway-failover.monitor-active" \
        "$data/../managed-switch/transition.pending" "$data/control-boot.intent"; do
        [ ! -e "$f" ] && [ ! -L "$f" ] || return 1
    done
    . "$lib/process-lock.sh" || return 1
    . "$lib/control-profile.sh" || return 1
    . "$lib/vid1-transition.sh" || return 1
    . "$lib/transaction-profile.sh" || return 1
    . "$lib/native-l3-boot.sh" || return 1
    . "$lib/offload-boot.sh" || return 1
    . "$lib/control-autostart.sh" || return 1
    [ "$(gf_lock_state "$run/gateway-failover.runner")" = absent ] || return 1
    [ "$(gf_native_l3_boot_read "$data/native-l3-boot.conf")" = l2-only ] || return 1
    [ "$(gf_offload_boot_read "$data/offload-boot.conf")" = software-only ] || return 1
    [ "$(gf_control_autostart_read "$data/control-autostart.conf")" != manual ] || return 1
    [ -f "$data/config" ] && [ ! -L "$data/config" ] || return 1
    mode=$(gf_controller_policy_mode "$data/config") || return 1
    case "$mode" in auto|lab) ;; *) return 1;; esac
    gf_control_load "$data/board.conf" || return 1
    gf_transaction_matches "$data" && gf_boot_id_changed "$data/transaction.boot" || return 1
    current=$(gf_boot_id_current) || return 1
    gf_fallback_pending_state_valid "$data" "$current" pre-phy || return 1
    for f in "$run/ax53-managed-switch.boot-ready" "$run/ax53-phy.boot-ready"; do
        if [ -e "$f" ] || [ -L "$f" ]; then
            ready=$(gf_boot_id_read "$f" 2>/dev/null) || return 1
            [ "$ready" != "$current" ] || return 1
        fi
    done
}
ax53_vendor_vlan_allowed() {
    ax53_vendor_allowed vlan
}
ax53_vendor_managed_state() {
    local managed="${GF_DATA_ROOT:-/tp_data}/managed-switch/config" value
    [ ! -L "$managed" ] || return 1
    [ -e "$managed" ] || { echo inactive; return 0; }
    [ -f "$managed" ] || return 1
    value=$(awk -F= '$1=="enabled"{n++;if(NF!=2||$2!~/^(0|1|"0"|"1")$/)bad=1;v=$2}
        END{if(n!=1||bad)exit 1;gsub(/"/,"",v);print v}' "$managed") || return 1
    case "$value" in 0) echo inactive;; 1) echo active;; *) return 1;; esac
}
# Preserve asynchronous stock ifup behavior only for an explicitly inactive
# managed-switch profile. In managed mode, keep the calling shell and its
# lease alive until the callback returns. Internal detached descendants are
# not proven quiescent by this contract.
ax53_vendor_callback() {
    local kind="$1" before after
    shift
    [ "$#" -gt 0 ] || return 1
    before=$(ax53_vendor_managed_state) || return 1
    case "$kind" in
        l3) ax53_vendor_allowed || return 1;;
        vlan) ax53_vendor_vlan_allowed || return 1;;
        *) return 1;;
    esac
    after=$(ax53_vendor_managed_state) || return 1
    [ "$before" = "$after" ] || return 1
    case "$after" in
        active) "$@";;
        inactive) "$@" & ;;
        *) return 1;;
    esac
}
ax53_vendor_allowed() {
    local scope="${1:-l3}"
    local data="${GF_DATA_ROOT:-/tp_data}/gateway-failover"
    local lib="${GF_LIB_ROOT:-/usr/lib/gateway-failover}" run="${GF_RUN_ROOT:-/var/run}"
    local identity pid start lease managed root created=0
    if [ "$scope" = vlan ]; then
        [ ! -e "$data/control.profile" ] && [ ! -L "$data/control.profile" ] &&
            [ ! -e "$data/vid1.owner" ] && [ ! -L "$data/vid1.owner" ] || return 1
    fi
    ax53_vendor_policy_allows || return 1
    managed=$(ax53_vendor_managed_state) || return 1
    if [ "$managed" = inactive ]; then
        # Preserve factory mode, but do not grant an inactive-path bypass
        # if a freeze or managed profile appeared during admission.
        [ "$(ax53_vendor_managed_state)" = inactive ] && ax53_vendor_policy_allows || return 1
        [ "$scope" != vlan ] || { [ ! -e "$data/control.profile" ] && [ ! -L "$data/control.profile" ] &&
            [ ! -e "$data/vid1.owner" ] && [ ! -L "$data/vid1.owner" ]; }
        return $?
    fi
    # Unit tests source this file from the repository; installed code uses
    # the fixed rootfs library. If unavailable, fail rather than mutate.
    . "$lib/process-lock.sh" || return 1
    identity=$(gf_identity "$$") || return 1
    set -- $identity
    [ "$#" -eq 2 ] || return 1
    pid=$1; start=$2
    root="$run/gateway-failover.vendor"
    [ ! -L "$root" ] || return 1
    mkdir -p "$root" || return 1
    [ -d "$root" ] && [ ! -L "$root" ] || return 1
    lease="$root/$pid.$start"
    # mkdir is atomic, including repeated nested calls in the same process.
    [ ! -L "$lease" ] || return 1
    if [ ! -d "$lease" ]; then
        mkdir "$lease" || return 1
        created=1
    fi
    [ -d "$lease" ] && [ ! -L "$lease" ] || {
        [ "$created" = 1 ] && rmdir "$lease" 2>/dev/null || true
        return 1
    }
    # Close the arm/profile race: a writer arriving after a freeze or
    # concurrent policy change cannot enter on a stale admission.
    if ! { [ "$(ax53_vendor_managed_state)" = active ] && ax53_vendor_policy_allows &&
        { [ "$scope" != vlan ] || { [ ! -e "$data/control.profile" ] && [ ! -L "$data/control.profile" ] &&
            [ ! -e "$data/vid1.owner" ] && [ ! -L "$data/vid1.owner" ]; }; }; }; then
        [ "$created" = 1 ] && rmdir "$lease" 2>/dev/null || true
        return 1
    fi
}
ax53_vendor_quiescent() {
    local run="${GF_RUN_ROOT:-/var/run}" root dir pid start current prune=0
    root="$run/gateway-failover.vendor"
    [ ! -L "$root" ] || return 1
    [ -e "$root" ] || return 0
    [ -d "$root" ] || return 1
    if command -v gf_lock_owned_by_ancestor >/dev/null 2>&1 &&
        gf_lock_owned_by_ancestor "$run/ax53-network.lock" >/dev/null 2>&1; then
        prune=1
    fi
    for dir in "$root/"*; do
        [ -e "$dir" ] || [ -L "$dir" ] || continue
        [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
        pid=${dir##*/}
        case "$pid" in *.*) ;; *) return 1;; esac
        start=${pid#*.};pid=${pid%%.*}
        case "$pid" in ""|0*|*[!0-9]*) return 1;; esac
        case "$start" in ""|0*|*[!0-9]*) return 1;; esac
        [ "${#pid}" -le 10 ] && [ "$pid" -gt 1 ] && [ "$pid" -le 2147483647 ] && [ "${#start}" -le 20 ] || return 1
        if current=$(gf_proc_start "$pid"); then
            [ "$current" != "$start" ] || return 1
        elif [ -d "/proc/$pid" ]; then return 1
        fi
        # Prune confirmed dead vendor lease directories when holding ax53-network.lock.
        [ "$prune" -eq 0 ] || rmdir "$dir" 2>/dev/null || :
    done
}
