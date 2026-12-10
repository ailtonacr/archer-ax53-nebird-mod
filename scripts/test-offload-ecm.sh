#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/telemetry.sh"
. "$LIB/process-lock.sh"
. "$LIB/offload-ecm.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base="$tmp/ecm"
mkdir -p "$base/ecm_nss_ipv4" "$base/ecm_nss_ipv6" "$base/ecm_db"
for af in ipv4 ipv6; do
    printf '0\n' > "$base/front_end_${af}_stop"
    for field in accelerated_count pending_accel_count pending_decel_count; do
        printf '0\n' > "$base/ecm_nss_$af/$field"
    done
done
printf '0\n' > "$base/ecm_db/defunct_all"
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
gf_ecm_inventory "$base" >/dev/null
reject gf_ecm_counters_drained "$base"
gf_ecm_suspend_and_drain "$base" 500
gf_ecm_counters_drained "$base"
gf_ecm_drain_bounded "$LIB" "$base" 500
[ "$(cat "$base/ecm_db/defunct_all")" = 1 ]
for field in accelerated_count pending_accel_count pending_decel_count; do
    printf '1\n' > "$base/ecm_nss_ipv4/$field"
    reject gf_ecm_suspend_and_drain "$base" 80
    printf '0\n' > "$base/ecm_nss_ipv4/$field"
done
# Asynchronous completion must be observed, not guessed from elapsed time.
printf '1\n' > "$base/ecm_nss_ipv6/pending_decel_count"
(sleep 0.12; printf '0\n' > "$base/ecm_nss_ipv6/pending_decel_count") &
writer=$!
gf_ecm_suspend_and_drain "$base" 1000
wait "$writer"
gf_ecm_counters_drained "$base"
# Missing or malformed observations must never yield a partial successful report.
printf 'junk\n' > "$base/ecm_nss_ipv6/accelerated_count"
reject gf_ecm_inventory "$base"
[ -z "$(gf_ecm_inventory "$base" || :)" ]
reject gf_ecm_suspend_and_drain "$base" 80
printf '0\n' > "$base/ecm_nss_ipv6/accelerated_count"
rm "$base/ecm_nss_ipv6/pending_decel_count"
reject gf_ecm_inventory "$base"
ln -s "$base/ecm_nss_ipv4/pending_decel_count" "$base/ecm_nss_ipv6/pending_decel_count"
reject gf_ecm_inventory "$base"
reject gf_ecm_suspend_and_drain "$base" 500
rm "$base/ecm_nss_ipv6/pending_decel_count"
printf '0\n' > "$base/ecm_nss_ipv6/pending_decel_count"
# Invalid and regressed clocks must not authorize drain.
(
    GF_CLOCK_FILE="$tmp/clock"
    printf 'bad\n' > "$GF_CLOCK_FILE"
    reject gf_ecm_suspend_and_drain "$base" 500
)
(
    gf_poll_now() { echo 10.00; }
    gf_poll_fresh() { return 1; }
    reject gf_ecm_suspend_and_drain "$base" 500
)
# Exact module inventory, no false OFF when a competing engine is present.
sys="$tmp/modules-sys"; modules="$tmp/modules"
mkdir "$sys"; : > "$modules"
[ "$(gf_ecm_observe "$modules" "$sys" "$tmp/missing")" = ecm_observation=absent ]
reject gf_ecm_observe "$modules" "$sys" "$base"
reject gf_ecm_observe "$modules" "$tmp/no-sys" "$tmp/missing"
mkdir "$sys/ecm"; printf 'ecm 1 0 - Live 0x0\n' > "$modules"
gf_ecm_observe "$modules" "$sys" "$base" | grep -Fxq ecm_observation=stopped-empty
printf '0\n' > "$base/front_end_ipv4_stop"
gf_ecm_observe "$modules" "$sys" "$base" | grep -Fxq ecm_observation=ipv4-enabled
printf '1\n' > "$base/front_end_ipv4_stop"
printf '1\n' > "$base/ecm_nss_ipv4/pending_decel_count"
gf_ecm_observe "$modules" "$sys" "$base" | grep -Fxq ecm_observation=not-drained
mkdir "$sys/shortcut_fe"
reject gf_ecm_observe "$modules" "$sys" "$base"
rmdir "$sys/shortcut_fe"
printf 'shortcut_fe 1 0 - Live 0x0\n' >> "$modules"
reject gf_ecm_observe "$modules" "$sys" "$base"
mkdir "$sys/shortcut_fe"
reject gf_ecm_observe "$modules" "$sys" "$base"
echo 'PASS: ECM native inventory, observation, stop/defunct ordering and fail-closed drain fixtures'
