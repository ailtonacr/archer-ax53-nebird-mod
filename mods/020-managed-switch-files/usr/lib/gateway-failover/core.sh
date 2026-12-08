# POSIX shell; pure policy, no network writes.
# Arguments: phase, consecutive samples, probe, failure limit, recovery limit,
# automatic return (0/1). Output: phase count action.
fo_step() {
    phase=$1 count=$2 probe=$3 fail_limit=$4 recovery_limit=$5 auto_return=$6
    case "$phase:$probe" in
        NORMAL:healthy|SUSPECT:healthy|NORMAL:degraded|SUSPECT:degraded|NORMAL:local-reachable|SUSPECT:local-reachable) echo "NORMAL 0 none" ;;
        NORMAL:down|SUSPECT:down)
            count=$((count + 1))
            if [ "$count" -ge "$fail_limit" ]; then
                echo "SUSPECT $fail_limit takeover"
            else
                echo "SUSPECT $count none"
            fi ;;
        NORMAL:*|SUSPECT:*) echo "SUSPECT 0 none" ;;
        FAILOVER:ready|RECOVERY:ready)
            count=$((count + 1))
            if [ "$count" -ge "$recovery_limit" ]; then
                if [ "$auto_return" = 1 ]; then
                    echo "RECOVERY $recovery_limit return"
                else
                    echo "RECOVERY $recovery_limit none"
                fi
            else
                echo "RECOVERY $count none"
            fi ;;
        FAILOVER:*|RECOVERY:*) echo "FAILOVER 0 none" ;;
        *) echo "ERROR 0 none" ;;
    esac
}

# Peer health is an availability hint, not proof of Internet or physical ownership.
fo_peer_health_classify() {
    case "$1:$2" in
        primary:healthy) case "$3" in 0) echo healthy;; 1) echo down;; *) echo unknown;; esac;;
        primary:down) echo down;;
        fallback:ready|fenced:ready) echo ready;;
        primary:degraded) echo degraded;;
        fallback:degraded|fenced:degraded) echo unknown;;
        primary:upstream-down) echo upstream-down;;
        # not-ready includes unsupported tools, FIB or configuration
        # ambiguity. A report on the control VLAN is not proof of failure.
        primary:not-ready) echo unknown;;
        fallback:healthy|fallback:upstream-down|fenced:healthy|fenced:upstream-down) echo ready;;
        *) echo unknown;;
    esac
}

# Bounded WAN trial polling. Each attempt MUST independently verify the
# fenced layout and control path. The adapter's outer timeout remains final.
# No retry on unknown/authentication/layout failure (rc != 1).
fo_wait_wan_trial() {
    local attempt=1 rc
    while [ "$attempt" -le 5 ]; do
        rc=0
        fo_wan_trial_sample || rc=$?
        case "$rc" in 0) return 0;; 1) ;; *) return 1;; esac
        [ "$attempt" -lt 5 ] || return 1
        if command -v fo_wan_trial_pause >/dev/null 2>&1; then
            fo_wan_trial_pause "$attempt" || return 1
        else
            sleep 2 || return 1
        fi
        attempt=$((attempt+1))
    done
    return 1
}

# WAN indicator describes the active gateway's own verified forwarding.
# Peer readiness and local ICMP alone must never light the green LED.
fo_wan_indicator() {
    case "$1:$2" in
        primary:healthy|fallback:healthy) echo green;;
        primary:down|primary:degraded|primary:upstream-down|fallback:upstream-down) echo orange;;
        *) echo unknown;;
    esac
}
fo_led_actions() {
    case "$1" in
        green) printf '%s\n' WAN0_OFF WAN1_ON;;
        orange) printf '%s\n' WAN1_OFF WAN0_ON;;
        *) return 1;;
    esac
}

# Keep sampling and supervisor scheduling on the same cadence.
# The integer interval is the recovery/observe period; auto NORMAL/SUSPECT
# use the accelerated cadence only for the explicitly supported profile.
fo_sample_period_ms() {
    case "$1:$2:$3" in
        auto:1:NORMAL) echo 500;;
        auto:1:SUSPECT) if [ "$4" -gt 0 ]; then echo 100; else echo 500; fi;;
        *) echo $(($2*1000));;
    esac
}

fo_failure_window_ms() {
    if [ "$1" = auto ] && [ "$2" -eq 1 ]; then
        echo $((($3-1)*100))
    else
        echo $(($2*$3*1000))
    fi
}
