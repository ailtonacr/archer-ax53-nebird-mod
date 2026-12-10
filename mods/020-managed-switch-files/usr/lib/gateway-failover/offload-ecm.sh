# AX53 stock ECM/NSS candidate. No module loading, policy changes or
# activation here. A zero ECM inventory is necessary, not sufficient,
# evidence of a drained hardware datapath. Do not use to authorize fencing.
gf_ecm_number() {
    local v
    [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
    v=$(cat "$1") || return 1
    case "$v" in 0) ;; [1-9]*) case "$v" in *[!0-9]*) return 1;; esac;; *) return 1;; esac
    [ "${#v}" -le 10 ] || return 1
    printf '%s\n' "$v"
}
gf_ecm_inventory() {
    local base="$1" af field value output=""
    for af in ipv4 ipv6; do
        value=$(gf_ecm_number "$base/front_end_${af}_stop") || return 1
        case "$value" in 0|1) ;; *) return 1;; esac
        output="$output
front_end_${af}_stop=$value"
        for field in accelerated_count pending_accel_count pending_decel_count; do
            value=$(gf_ecm_number "$base/ecm_nss_$af/$field") || return 1
            output="$output
$af.$field=$value"
        done
    done
    printf '%s\n' "${output#?}"
}
gf_ecm_counters_drained() {
    local base="$1" af field
    for af in ipv4 ipv6; do
        [ "$(gf_ecm_number "$base/front_end_${af}_stop")" = 1 ] || return 1
        for field in accelerated_count pending_accel_count pending_decel_count; do
            [ "$(gf_ecm_number "$base/ecm_nss_$af/$field")" = 0 ] || return 1
        done
    done
}
# Lab primitive only. Caller must hold verified isolation/ownership and
# exclude competing engines/writers; this does not establish those conditions.
# Do not call from a production transition until the physical ABI is proven.
gf_ecm_suspend_and_drain() {
    local base="$1" budget="$2" start now polls=0
    case "$budget" in ''|*[!0-9]*|0*) return 1;; esac
    [ "${#budget}" -le 4 ] && [ "$budget" -le 5000 ] || return 1
    gf_ecm_inventory "$base" >/dev/null || return 1
    [ -f "$base/ecm_db/defunct_all" ] &&
        [ ! -L "$base/ecm_db/defunct_all" ] &&
        [ -w "$base/ecm_db/defunct_all" ] || return 1
    start=$(gf_mono_now) || return 1
    printf '1\n' > "$base/front_end_ipv4_stop" || return 1
    printf '1\n' > "$base/front_end_ipv6_stop" || return 1
    [ "$(gf_ecm_number "$base/front_end_ipv4_stop")" = 1 ] &&
        [ "$(gf_ecm_number "$base/front_end_ipv6_stop")" = 1 ] || return 1
    printf '1\n' > "$base/ecm_db/defunct_all" || return 1
    # Bounded polling; never assume that a fixed delay drained hardware.
    # Outer timeout is also required for production, as debugfs I/O may block.
    while [ "$polls" -lt 100 ]; do
        now=$(gf_mono_now) || return 1
        [ "$(gf_mono_diff_ms "$start" "$now")" -lt "$budget" ] || return 1
        gf_ecm_counters_drained "$base" && return 0
        polls=$((polls+1))
        sleep 0.05 || return 1
    done
    return 1
}
