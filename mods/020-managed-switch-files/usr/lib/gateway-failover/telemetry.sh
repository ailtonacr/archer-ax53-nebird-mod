# Monotonic sub-second instrumentation and volatile transition telemetry.
# Never writes to persistent flash (/tp_data) or logs secrets, keys, or nonces.
# internal_outage_est_ms sums controller-internal fence and cutover steps only;
# it is NOT a measurement of end-user client-observed downtime.

gf_mono_now() {
    local tok s frac
    IFS=' ' read -r tok _ < "${GF_CLOCK_FILE:-/proc/uptime}" 2>/dev/null || return 1
    case "$tok" in
        *.*.*) return 1;;
        *.*)
            s=${tok%%.*}
            frac=${tok#*.}
            case "$s" in ''|*[!0-9]*) return 1;; esac
            case "$frac" in ''|*[!0-9]*) return 1;; esac;;
        *)
            case "$tok" in ''|*[!0-9]*) return 1;; esac;;
    esac
    printf '%s\n' "$tok"
}

gf_mono_now_safe() {
    gf_mono_now || printf '0\n'
}

gf_mono_diff_ms() {
    local t0="${1:-0}" t1="${2:-0}" s0 f0 s1 f1 ds dms ms
    case "$t0:$t1" in
        *.*.*:*|*:*.*.*) printf '0\n'; return 0;;
    esac
    case "$t0" in
        *.*) s0=${t0%%.*}; f0=${t0#*.};;
        *) s0=$t0; f0='';;
    esac
    case "$t1" in
        *.*) s1=${t1%%.*}; f1=${t1#*.};;
        *) s1=$t1; f1='';;
    esac
    case "$s0" in ''|*[!0-9]*) printf '0\n'; return 0;; esac
    case "$s1" in ''|*[!0-9]*) printf '0\n'; return 0;; esac
    case "$f0" in *[!0-9]*) printf '0\n'; return 0;; esac
    case "$f1" in *[!0-9]*) printf '0\n'; return 0;; esac
    # Fast 32-bit-safe pure-shell path for standard <=3 fractional digits (/proc/uptime uses 2).
    if [ "${#f0}" -le 3 ] && [ "${#f1}" -le 3 ] && [ "${#s0}" -le 9 ] && [ "${#s1}" -le 9 ]; then
        while [ "${#f0}" -lt 3 ]; do f0="${f0}0"; done
        while [ "${#f1}" -lt 3 ]; do f1="${f1}0"; done
        while case "$s0" in 0[0-9]*) s0=${s0#0};; *) false;; esac; do :; done
        while case "$s1" in 0[0-9]*) s1=${s1#0};; *) false;; esac; do :; done
        case "$f0" in 00[0-9]) f0=${f0#00};; 0[0-9][0-9]) f0=${f0#0};; esac
        case "$f1" in 00[0-9]) f1=${f1#00};; 0[0-9][0-9]) f1=${f1#0};; esac
        if [ "$s1" -lt "$s0" ] || { [ "$s1" -eq "$s0" ] && [ "$f1" -le "$f0" ]; }; then
            printf '0\n'
            return 0
        fi
        ds=$((s1 - s0))
        if [ "$ds" -le 2000000 ]; then
            dms=$((f1 - f0))
            if [ "$dms" -lt 0 ]; then
                ds=$((ds - 1))
                dms=$((dms + 1000))
            fi
            ms=$((ds * 1000 + dms))
            printf '%s\n' "$ms"
            return 0
        fi
    fi
    LC_ALL=C awk -v t0="$t0" -v t1="$t1" 'BEGIN {
        d = (t1 - t0) * 1000
        if (d < 0) d = 0
        printf "%.0f\n", d + 0.5
    }' </dev/null 2>/dev/null || printf '0\n'
}

gf_telemetry_log_path() {
    printf '%s\n' "${GF_TELEMETRY_LOG:-${GF_RUN_ROOT:-/var/run}/gateway-failover.telemetry}"
}

gf_telemetry_trim() {
    local file="$1" lines tmp
    [ -f "$file" ] && [ ! -L "$file" ] || return 0
    lines=$(wc -l < "$file" 2>/dev/null) || return 0
    case "$lines" in ''|*[!0-9]*) return 0;; esac
    [ "$lines" -gt 256 ] || return 0
    tmp=$(mktemp "$file.tmp.XXXXXX" 2>/dev/null) || return 0
    if tail -n 192 "$file" > "$tmp" 2>/dev/null && chmod 0600 "$tmp" 2>/dev/null && mv "$tmp" "$file" 2>/dev/null; then
        :
    else
        rm -f "$tmp" 2>/dev/null || :
    fi
}

gf_telemetry_emit() {
    [ "${GF_TELEMETRY_DISABLED:-0}" != 1 ] || return 0
    local op="$1" phase="$2" step="$3" rc="$4" elapsed_ms="$5" extra="${6:-}"
    local log dir ts
    log=$(gf_telemetry_log_path)
    dir=${log%/*}
    [ -n "$dir" ] && [ -d "$dir" ] && [ ! -L "$dir" ] || return 0
    { [ ! -e "$log" ] || [ -f "$log" ]; } && [ ! -L "$log" ] || return 0
    ts=$(gf_mono_now_safe)
    if [ -n "$extra" ]; then
        printf 'ts=%s op=%s phase=%s step=%s rc=%s elapsed_ms=%s %s\n' \
            "$ts" "$op" "$phase" "$step" "$rc" "$elapsed_ms" "$extra" >> "$log" 2>/dev/null || return 0
    else
        printf 'ts=%s op=%s phase=%s step=%s rc=%s elapsed_ms=%s\n' \
            "$ts" "$op" "$phase" "$step" "$rc" "$elapsed_ms" >> "$log" 2>/dev/null || return 0
    fi
    _GF_TM_COUNT=$(( ${_GF_TM_COUNT:-0} + 1 ))
    if [ $((_GF_TM_COUNT % 16)) -eq 1 ]; then
        gf_telemetry_trim "$log"
    fi
}

gf_telemetry_link_change() {
    [ "${GF_TELEMETRY_DISABLED:-0}" != 1 ] || return 0
    local state="$1" run="${GF_RUN_ROOT:-/var/run}" file tmp previous=unknown
    case "$state" in up|down|unknown) ;; *) return 1;; esac
    file="$run/gateway-failover.primary-link"
    if [ -f "$file" ] && [ ! -L "$file" ]; then
        IFS= read -r previous < "$file" || previous=unknown
        case "$previous" in up|down|unknown) ;; *) previous=unknown;; esac
    fi
    [ "$previous" != "$state" ] || return 0
    tmp=$(mktemp "$file.tmp.XXXXXX" 2>/dev/null) || return 0
    if printf '%s\n' "$state" > "$tmp" && chmod 0600 "$tmp" && mv "$tmp" "$file"; then
        gf_telemetry_emit link primary-trunk "carrier-$state" 0 0 \
            "from=$previous to=$state reason=carrier-change"
    else
        rm -f "$tmp" 2>/dev/null || :
    fi
}

gf_step_phase() {
    local op="$1" step="$2"
    case "$op:$step" in
        takeover:primary-layout|takeover:local-services-off|takeover:snapshot-profile|takeover:prepare-firewall)
            printf 'prep\n';;
        takeover:fence-primary|takeover:verify-fenced)
            if [ "${GF_TM_SEEN_FENCE:-0}" = 0 ]; then
                printf 'fence\n'
            else
                printf 'cutover\n'
            fi;;
        takeover:enable-local-wan|takeover:claim-gateway|takeover:start-routing|takeover:start-dns-dhcp)
            printf 'cutover\n';;
        return:verify-fenced)
            if [ "${GF_TM_SEEN_RELEASE:-0}" = 0 ]; then
                printf 'prep\n'
            else
                printf 'cutover\n'
            fi;;
        return:verify-return-source|return:primary-ready-isolated)
            printf 'prep\n';;
        return:stop-dns-dhcp|return:stop-routing|return:disable-local-wan|return:release-gateway|return:local-services-off|\
        finish-return:open-primary-wan-test|finish-return:verify-primary-wan|finish-return:reconnect-primary)
            printf 'cutover\n';;
        finish-return:verify-primary-forwarding|verify-takeover:*|verify-return:*|verify-isolated:*)
            printf 'verify\n';;
        compensate:*|restore-fallback:*)
            printf 'compensate\n';;
        recover-isolated:*|recover-primary:*)
            printf 'restore\n';;
        *)
            printf 'other\n';;
    esac
}

gf_telemetry_phase_reset() {
    GF_TM_PREP_MS=0
    GF_TM_FENCE_MS=0
    GF_TM_CUTOVER_MS=0
    GF_TM_RESTORE_MS=0
    GF_TM_VERIFY_MS=0
    GF_TM_COMP_MS=0
    GF_TM_SEEN_FENCE=0
    GF_TM_SEEN_RELEASE=0
}

gf_telemetry_phase_add() {
    local phase="$1" ms="${2:-0}"
    case "$ms" in ''|*[!0-9]*) ms=0;; esac
    case "$phase" in
        prep) GF_TM_PREP_MS=$(( ${GF_TM_PREP_MS:-0} + ms ));;
        fence) GF_TM_FENCE_MS=$(( ${GF_TM_FENCE_MS:-0} + ms ));;
        cutover) GF_TM_CUTOVER_MS=$(( ${GF_TM_CUTOVER_MS:-0} + ms ));;
        restore) GF_TM_RESTORE_MS=$(( ${GF_TM_RESTORE_MS:-0} + ms ));;
        verify) GF_TM_VERIFY_MS=$(( ${GF_TM_VERIFY_MS:-0} + ms ));;
        compensate) GF_TM_COMP_MS=$(( ${GF_TM_COMP_MS:-0} + ms ));;
    esac
}

gf_telemetry_phases_save() {
    local run="${GF_RUN_ROOT:-/var/run}" file tmp
    file="$run/gateway-failover.txn-phases"
    [ -d "$run" ] && [ ! -L "$run" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } && [ ! -L "$file" ] || return 0
    tmp=$(mktemp "$file.tmp.XXXXXX" 2>/dev/null) || return 0
    if printf '%s %s %s %s %s %s\n' \
        "${GF_TM_PREP_MS:-0}" "${GF_TM_FENCE_MS:-0}" "${GF_TM_CUTOVER_MS:-0}" \
        "${GF_TM_RESTORE_MS:-0}" "${GF_TM_VERIFY_MS:-0}" "${GF_TM_COMP_MS:-0}" > "$tmp" 2>/dev/null &&
        chmod 0600 "$tmp" 2>/dev/null && mv "$tmp" "$file" 2>/dev/null; then
        :
    else
        rm -f "$tmp" 2>/dev/null || :
    fi
}

gf_telemetry_phases_load() {
    local run="${GF_RUN_ROOT:-/var/run}" file a b c d e f extra val
    file="$run/gateway-failover.txn-phases"
    gf_telemetry_phase_reset
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    read -r a b c d e f extra < "$file" 2>/dev/null || return 1
    [ -z "${extra:-}" ] || return 1
    for val in "$a" "$b" "$c" "$d" "$e" "$f"; do
        case "$val" in ''|*[!0-9]*) return 1;; esac
    done
    GF_TM_PREP_MS=$a GF_TM_FENCE_MS=$b GF_TM_CUTOVER_MS=$c
    GF_TM_RESTORE_MS=$d GF_TM_VERIFY_MS=$e GF_TM_COMP_MS=$f
    return 0
}

gf_telemetry_summary() {
    [ "${GF_TELEMETRY_DISABLED:-0}" != 1 ] || return 0
    local op="$1" rc="$2" total_ms="$3" prep_ms="$4" internal_outage_est_ms="$5" verify_ms="$6" comp_ms="$7" detail="${8:-}"
    local run="${GF_RUN_ROOT:-/var/run}" file tmp ts line
    ts=$(gf_mono_now_safe)
    line="op=$op rc=$rc total_ms=$total_ms prep_ms=$prep_ms internal_outage_est_ms=$internal_outage_est_ms verify_ms=$verify_ms compensate_ms=$comp_ms ts=$ts"
    if [ -n "$detail" ]; then
        line="$line $detail"
    fi
    file="$run/gateway-failover.last-timing"
    if [ -d "$run" ] && [ ! -L "$run" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } && [ ! -L "$file" ]; then
        tmp=$(mktemp "$file.tmp.XXXXXX" 2>/dev/null) || tmp=""
        if [ -n "$tmp" ]; then
            if printf '%s\n' "$line" > "$tmp" 2>/dev/null && chmod 0600 "$tmp" 2>/dev/null && mv "$tmp" "$file" 2>/dev/null; then
                :
            else
                rm -f "$tmp" 2>/dev/null || :
            fi
        fi
    fi
    gf_telemetry_emit "$op" summary total "$rc" "$total_ms" \
        "prep_ms=$prep_ms internal_outage_est_ms=$internal_outage_est_ms verify_ms=$verify_ms compensate_ms=$comp_ms${detail:+ $detail}"
    logger -t ax53-failover "transition_timing $line" 2>/dev/null || :
}
