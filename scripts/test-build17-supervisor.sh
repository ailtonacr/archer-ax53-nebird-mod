#!/bin/sh
# Exercise the actual supervisor loop with deterministic private workers/clock.
# Only PID1 identity, hardware, worker outcomes and the clock are fixtures.
set -eu
umask 077
if [ -z "${GF_SUP_TEST:-}" ]; then
    GF_SUP_TEST=$(mktemp -d)
    GF_SUP_ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
    export GF_SUP_TEST GF_SUP_ROOT
    trap 'rm -rf "$GF_SUP_TEST"' EXIT
    cp "$0" "$GF_SUP_TEST/worker"
    chmod 700 "$GF_SUP_TEST/worker"
    "$GF_SUP_TEST/worker"
    exit $?
fi
RUN="$GF_SUP_TEST"
DATA="$RUN/data"
STATE="$RUN/state"
JOURNAL="$RUN/journal"
MONITOR_ACTIVE="$RUN/active"
MONITOR_REQUEST="$RUN/request"
LIB="$GF_SUP_ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$GF_SUP_ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
case "${1:-}" in
    runner-policy) echo 'auto 1'; exit 0;;
    boot-fallback-pending) exit 1;;
    boot-check) exit 0;;
    tick-auto)
        n=$(cat "$RUN/n")
        n=$((n+1))
        printf '%s\n' "$n" > "$RUN/n"
        cat "$RUN/clock" >> "$RUN/starts"
        case "$n" in
            1) phase=NORMAL; count=0; duration=50;;
            2) phase=SUSPECT; count=1; duration=50;;
            3) phase=SUSPECT; count=2; duration=150;;
            4) phase=FAILOVER; count=0; duration=50;;
            5) phase=RECOVERY; count=1; duration=50;;
            6) phase=NORMAL; count=0; duration=50;;
            7) exit 75;;
            *) exit 1;;
        esac
        probe=healthy
        case "$phase" in SUSPECT) probe=down;; RECOVERY) probe=ready;; FAILOVER) probe=unknown;; esac
        printf '%s %s %s none 0 0 auto:1:3:30:1 0\n' "$phase" "$count" "$probe" > "$STATE"
        echo $(( $(cat "$RUN/clock") + duration )) > "$RUN/clock"
        exit 0;;
esac
. "$LIB/core.sh"
. "$LIB/telemetry.sh"
awk '/^controller_pause_ms\(\) \{/{infn=1} /^controller_admit\(\) \{/{infn=0} infn{print}' "$CLI" > "$RUN/pause.sh"
awk '/^supervise\(\) \{/{infn=1} /^status_qualification\(\) \(\{?/{infn=0} /^status_qualification\(\)/{infn=0} infn{print}' "$CLI" > "$RUN/supervisor.sh"
awk '/^state_time_valid\(\) \{/{infn=1} /^save_state\(\) \{/{infn=0} /^read_runtime_state\(\) \{/{infn=1} /^load_state\(\) \{/{infn=0} /^controller_service_wan_due\(\) \{/{infn=1} /^controller_pause\(\) \{/{infn=0} infn{print}' "$CLI" > "$RUN/records.sh"
. "$RUN/records.sh"
. "$RUN/pause.sh"
. "$RUN/supervisor.sh"
gf_proc_parent() { echo 1; }
gf_identity() { echo '123 456'; }
atomic() { printf '%s\n' "$2" > "$1"; }
controller_dispatch_one() { return 1; }
controller_has_requests() { return 1; }
gf_admin_waiting_present() { return 1; }
gf_led_bridge_enabled() { return 1; }
gf_journal_is() { [ "$(cat "$1")" = "$2" ]; }
monotonic_now() { echo $(( $(cat "$RUN/clock") / 1000 )); }
monotonic_now_precise() { awk '{printf "%.3f\n",$1/1000}' "$RUN/clock"; }
gf_sleep_ms() { echo $(( $(cat "$RUN/clock") + $1 )) > "$RUN/clock"; }
controller_pause() {
    # Exit after the mock worker signals lock contention; verify backoff.
    [ "$1" -eq 2 ] || exit 1
    [ "$(cat "$RUN/n")" -eq 7 ] || exit 1
    expected=$(printf '0\n500\n600\n750\n1750\n2750\n3250')
    [ "$(cat "$RUN/starts")" = "$expected" ] || { cat "$RUN/starts" >&2; exit 1; }
    echo 'OK: actual supervisor start-to-start NORMAL/SUSPECT/overrun/recovery cadence and lock backoff (fixture)'
    exit 0
}
die() { echo "$*" >&2; exit 1; }
mkdir "$DATA"
echo stable:NORMAL > "$JOURNAL"
echo auto > "$MONITOR_REQUEST"
echo 0 > "$RUN/n"
echo 0 > "$RUN/clock"
supervise
