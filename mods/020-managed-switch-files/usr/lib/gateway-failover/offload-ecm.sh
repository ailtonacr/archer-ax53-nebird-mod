# AX53 stock ECM/NSS candidate. No module loading or policy changes here.
# IPv4 resume is an isolated-lab primitive only. A zero inventory is necessary, not sufficient,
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
# Attempt both stop flags even if the first write fails. A partial suspension
# is never a drain proof. Read back each flag before requesting defunct_all.
gf_ecm_suspend_frontends() {
    local base="$1" af flag failed=0 value
    for af in ipv4 ipv6; do
        flag="$base/front_end_${af}_stop"
        value=$(gf_ecm_number "$flag") || { failed=1; continue; }
        case "$value" in 0|1) ;; *) failed=1; continue;; esac
        [ -w "$flag" ] || { failed=1; continue; }
        printf '1\n' > "$flag" || failed=1
    done
    [ "$failed" -eq 0 ] &&
        [ "$(gf_ecm_number "$base/front_end_ipv4_stop")" = 1 ] &&
        [ "$(gf_ecm_number "$base/front_end_ipv6_stop")" = 1 ]
}

# Stable failure vocabulary for the isolated native drain worker. This
# is a diagnostic result only, never proof of physical datapath drain.
gf_ecm_drain_failure() {
    printf 'ecm_drain_failure=%s\n' "$1"
    return 1
}

gf_ecm_suspend_and_drain() {
    local base="$1" budget="$2" start="" clock_valid=0 polls=0 defunct
    case "$budget" in ''|*[!0-9]*|0*) gf_ecm_drain_failure invalid-budget; return 1;; esac
    if [ "${#budget}" -gt 4 ] || [ "$budget" -gt 5000 ]; then
        gf_ecm_drain_failure invalid-budget; return 1
    fi
    # Timing failure must not prevent the best-effort native stop operation.
    if start=$(gf_poll_now) && gf_poll_fresh "$start" "$budget"; then
        clock_valid=1
    fi
    gf_ecm_suspend_frontends "$base" ||
        { gf_ecm_drain_failure frontend-stop-unverified; return 1; }
    defunct="$base/ecm_db/defunct_all"
    [ -f "$defunct" ] && [ ! -L "$defunct" ] && [ -w "$defunct" ] ||
        { gf_ecm_drain_failure defunct-unavailable; return 1; }
    printf '1\n' > "$defunct" ||
        { gf_ecm_drain_failure defunct-write-failed; return 1; }
    [ "$clock_valid" -eq 1 ] ||
        { gf_ecm_drain_failure clock-unverified; return 1; }
    gf_ecm_inventory "$base" >/dev/null ||
        { gf_ecm_drain_failure counter-abi-unverified; return 1; }
    while [ "$polls" -lt 100 ]; do
        gf_poll_fresh "$start" "$budget" ||
            { gf_ecm_drain_failure deadline-or-clock; return 1; }
        if gf_ecm_counters_drained "$base"; then
            gf_poll_fresh "$start" "$budget" ||
                { gf_ecm_drain_failure deadline-or-clock; return 1; }
            return 0
        fi
        polls=$((polls+1))
        gf_sleep_ms 50 ||
            { gf_ecm_drain_failure poll-sleep-failed; return 1; }
    done
    gf_ecm_drain_failure poll-limit
}
# Use the already qualified GNU timeout rather than inventing a watchdog.
# Lab callers must hold ownership/fencing for the entire child lifetime.
# A timeout/nonzero result is UNKNOWN; it never authorizes reconnection.
gf_ecm_drain_bounded() {
    local lib="$1" base="$2" budget="$3"
    case "$budget" in ''|*[!0-9]*|0*) return 1;; esac
    [ "${#budget}" -le 4 ] && [ "$budget" -le 5000 ] || return 1
    timeout -k 0.2 6 sh -c '
        . "$1/process-lock.sh" || exit 1
        . "$1/offload-policy.sh" || exit 1
        . "$1/offload-ecm.sh" || exit 1
        gf_ecm_suspend_and_drain "$2" "$3"
    ' sh "$lib" "$base" "$budget"
}

# Measure the complete native drain invocation, including process overhead.
# Preserve its status. A clock failure is an unknown result, not success.
gf_ecm_drain_report() {
    local start="" elapsed rc=0 report failure
    start=$(gf_poll_now) || start=""
    report=$(gf_ecm_drain_bounded "$@") || rc=$?
    case "$rc:$report" in
        0:) failure=none;;
        124:*|137:*) failure=worker-timeout;;
        0:*) failure=unexpected-worker-output; rc=1;;
        *)
            case "$report" in
                ecm_drain_failure=invalid-budget|ecm_drain_failure=frontend-stop-unverified|ecm_drain_failure=defunct-unavailable|ecm_drain_failure=defunct-write-failed|ecm_drain_failure=clock-unverified|ecm_drain_failure=counter-abi-unverified|ecm_drain_failure=deadline-or-clock|ecm_drain_failure=poll-sleep-failed|ecm_drain_failure=poll-limit)
                    failure=${report#*=};;
                *) failure=worker-unverified;;
            esac;;
    esac
    if [ -n "$start" ] && elapsed=$(_gf_poll_elapsed_ms "$start"); then
        printf 'ecm_drain_elapsed_ms=%s\n' "$elapsed"
    else
        printf 'ecm_drain_elapsed_ms=unknown\n'
        if [ "$rc" -eq 0 ]; then rc=1; failure=clock-unverified; fi
    fi
    printf 'ecm_drain_failure=%s\necm_drain_rc=%s\n' "$failure" "$rc"
    return "$rc"
}

# Bound diagnostics independently of the controller's broader timeout.
# Never expose partial inventory as a successful observation.
gf_ecm_observe_bounded() {
    local lib="$1" report
    shift
    if report=$(timeout -k 0.2 2 sh -c '
        . "$1/offload-policy.sh" || exit 1
        . "$1/offload-ecm.sh" || exit 1
        shift
        gf_ecm_observe "$@"
    ' sh "$lib" "$@" 2>/dev/null); then
        printf '%s\n' "$report"
    else
        printf 'ecm_observation=unknown\n'
        return 1
    fi
}

# Observational status only, never sufficient for authorizing a transition.
# Accept the exact known NSS frontend inventory, and refuse competing engines.
# "stopped-empty" means ECM's own counters are zero, NOT proof of hardware drain.
gf_ecm_observe() {
    local modules="$1" sys="$2" base="$3" snapshot inventory report after verified
    snapshot=$(cat "$modules") || { echo ecm_observation=unknown; return 1; }
    inventory=$(gf_offload_inventory_snapshot "$snapshot" "$sys") ||
        { echo ecm_observation=unknown; return 1; }
    case "$inventory" in
        "")
            [ ! -e "$base" ] && [ ! -L "$base" ] || { echo ecm_observation=unknown; return 1; }
            verified=$(gf_offload_inventory "$modules" "$sys") ||
                { echo ecm_observation=unknown; return 1; }
            [ -z "$verified" ] || { echo ecm_observation=unknown; return 1; }
            echo ecm_observation=absent
            return 0;;
        ecm) ;;
        *) echo ecm_observation=unknown; return 1;;
    esac
    if [ -d "$base/ecm_sfe_ipv4" ] || [ -d "$base/ecm_sfe_ipv6" ]; then
        echo ecm_observation=unknown; return 1
    fi
    report=$(gf_ecm_inventory "$base") || { echo ecm_observation=unknown; return 1; }
    # Second observation is required even though these are diagnostics;
    # counters may change asynchronously. Do not infer quiescence from drift.
    after=$(cat "$modules") || { echo ecm_observation=unknown; return 1; }
    verified=$(gf_offload_inventory_snapshot "$after" "$sys") ||
        { echo ecm_observation=unknown; return 1; }
    [ "$after" = "$snapshot" ] && [ "$verified" = "$inventory" ] ||
        { echo ecm_observation=unknown; return 1; }
    if printf '%s\n' "$report" | awk -F= '
        $1~/^front_end_ipv[46]_stop$/ && $2==1 {stopped++}
        $1~/^(ipv4|ipv6)\.(accelerated_count|pending_accel_count|pending_decel_count)$/ && $2==0 {empty++}
        END{exit !(stopped==2 && empty==6)}'; then
        if gf_ecm_counters_drained "$base"; then echo ecm_observation=stopped-empty
        else echo ecm_observation=unknown; return 1; fi
    elif printf '%s\n' "$report" | grep -Fxq front_end_ipv4_stop=0; then
        echo ecm_observation=ipv4-enabled
    else
        echo ecm_observation=not-drained
    fi
    printf '%s\n' "$report"
}

# Isolated bench only: use the native stop flag, leave Wi-Fi redirect off
# and IPv6 suspended. Require a known stopped NSS inventory before writing.
# A failure after the write requires the caller to drain or retain isolation.
gf_ecm_lab_resume_ipv4() {
    local modules="$1" sys="$2" base="$3" redirect="$4" report
    report=$(gf_ecm_observe "$modules" "$sys" "$base") || return 1
    printf '%s\n' "$report" | grep -Fxq ecm_observation=stopped-empty || return 1
    [ "$(gf_ecm_number "$redirect")" = 0 ] || return 1
    [ "$(gf_ecm_number "$base/ecm_nss_ipv4/register_L3_hook")" = 1 ] || return 1
    # If the stock module exposes its parameter, refuse a non-NSS selection.
    if [ -e "$sys/ecm/parameters/front_end_selection" ]; then
        [ "$(gf_ecm_number "$sys/ecm/parameters/front_end_selection")" = 1 ] || return 1
    fi
    gf_ecm_counters_drained "$base" || return 1
    printf '0\n' > "$base/front_end_ipv4_stop" || return 1
    gf_ecm_lab_ipv4_report "$modules" "$sys" "$base" "$redirect" >/dev/null
}

# Observe each trial interval. Stop the trial if IPv6, redirect or a
# competing engine appears. This is not a datapath security proof.
gf_ecm_lab_ipv4_report() {
    local modules="$1" sys="$2" base="$3" redirect="$4" report field
    [ "$(gf_ecm_number "$base/front_end_ipv4_stop")" = 0 ] &&
        [ "$(gf_ecm_number "$base/front_end_ipv6_stop")" = 1 ] &&
        [ "$(gf_ecm_number "$redirect")" = 0 ] &&
        [ "$(gf_ecm_number "$base/ecm_nss_ipv4/register_L3_hook")" = 1 ] || return 1
    for field in accelerated_count pending_accel_count pending_decel_count; do
        [ "$(gf_ecm_number "$base/ecm_nss_ipv6/$field")" = 0 ] || return 1
    done
    report=$(gf_ecm_observe "$modules" "$sys" "$base") || return 1
    printf '%s\n' "$report" | grep -Fxq ecm_observation=ipv4-enabled || return 1
    printf '%s\n' "$report"
}

# Classify an observation, not the physical datapath. In particular,
# stopped-empty cannot be used as authorization to reconnect the primary.
gf_ecm_runtime_state() {
    local report="$1" observation
    observation=$(printf '%s\n' "$report" | awk -F= '
        $1=="ecm_observation" {n++;value=$2}
        END{if(n!=1)exit 1;print value}') || return 1
    case "$observation" in
        absent) printf '%s\n' OFF;;
        stopped-empty) printf '%s\n' COUNTERS-DRAINED;;
        ipv4-enabled) printf '%s\n' IPV4-ENABLED;;
        not-drained|unknown) printf '%s\n' UNKNOWN;;
        *) return 1;;
    esac
}

# Plan the native lifecycle without performing a module or network write.
# "hold" means no topology mutation is authorized by this plan. The
# existing software-only admission still requires absent modules.
gf_ecm_runtime_action() {
    local journal="$1" dns="$2" state="$3" work="$4" owner="$5"
    case "$work" in idle|wan-change|return|recovery|boot) ;; *) return 1;; esac
    case "$state" in OFF|COUNTERS-DRAINED|IPV4-ENABLED|UNKNOWN) ;; *) return 1;; esac
    case "$journal" in
        stable:NORMAL|none|pending:takeover|pending:return|stable:FAILOVER) ;;
        *) printf '%s\n' hold; return 0;;
    esac
    if [ "$state" != OFF ]; then
        # A counter observation cannot release the fence, even if no
        # connection is counted. No automatic unload or restore here.
        printf '%s\n' hold
        return 0
    fi
    if [ "$journal" = stable:FAILOVER ] && [ "$dns" = full ] &&
        [ "$work" = idle ] && [ "$owner" = verified ]; then
        printf '%s\n' eligible-for-qualification
    else
        printf '%s\n' remain-software-only
    fi
}
