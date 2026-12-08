#!/bin/sh
# Refresh a small volatile health snapshot independently of HTTP delivery.
set -eu

LIB=${GF_HEALTH_LIB:-/usr/lib/ax53-gateway-control}
DATA=${GF_HEALTH_DATA:-/etc/ax53-gateway-control}
RUN=${GF_HEALTH_RUN:-/var/run/ax53-gateway-control}
. "$LIB/control-profile.sh"
. "$LIB/control-runtime.sh"
gf_control_load "$DATA/board.conf"
mkdir -p "$RUN"
chmod 0700 "$RUN"

refresh_health() {
    local state stamp tmp
    stamp=$(gf_owrt_monotonic_ms) || return 1
    if ! gf_owrt_health_profile_load "$DATA/health-profile.conf" ||
        ! gf_owrt_control_ready; then
        state=NOT_READY
    else
        case "$(gf_owrt_primary_state 2>/dev/null || printf not-ready)" in
            healthy) state=HEALTHY;;
            degraded) state=DEGRADED;;
            upstream-down) state=UPSTREAM_DOWN;;
            ready) state=READY;;
            not-ready) state=NOT_READY;;
            *) state=NOT_READY;;
        esac
    fi
    gf_owrt_control_ready || state=NOT_READY
    tmp="$RUN/health.tmp.$$"
    (umask 077; printf '%s %s\n' "$state" "$stamp" > "$tmp") || return 1
    chmod 0600 "$tmp"
    mv -f "$tmp" "$RUN/health"
}

if [ "${GF_HEALTH_ONCE:-0}" = 1 ]; then
    refresh_health
    exit $?
fi

while :; do
    started=$(gf_owrt_monotonic_ms) || exit 1
    refresh_health || :
    finished=$(gf_owrt_monotonic_ms) || exit 1
    elapsed=$((finished-started))
    if [ "$elapsed" -lt 1000 ]; then
        remaining=$((1000-elapsed))
        if command -v usleep >/dev/null 2>&1; then
            usleep $((remaining*1000)) 2>/dev/null || sleep 1
        else
            sleep 1
        fi
    fi
done
