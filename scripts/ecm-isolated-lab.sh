#!/bin/sh
# NOT packaged into production firmware. Run only on a physically isolated
# AX53 with a direct recovery path and dedicated test endpoints. Never run
# on a router connected to the homelab or ISP. No route/firewall changes here.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
die() { printf 'ecm-lab: %s\n' "$*" >&2; exit 1; }
[ "$#" -eq 2 ] && [ "$1" = --confirmed-isolated-bench ] ||
    die 'requires isolated bench confirmation and trial seconds (0..60)'
seconds="$2"
case "$seconds" in 0) ;; [1-9]|[1-5][0-9]|60) ;; *) die 'trial duration must be 0..60 seconds';; esac
[ "$(id -u)" = 0 ] && [ -t 0 ] || die 'local interactive root session required'
# Do not accept environment overrides for the deployed runtime.
export GF_LIB_ROOT=/usr/lib/gateway-failover GF_DATA_ROOT=/tp_data GF_RUN_ROOT=/var/run
unset GF_CLOCK_FILE GF_FORCE_GLOBAL_SYNC
lib="$GF_LIB_ROOT"
data="$GF_DATA_ROOT/gateway-failover"
run="$GF_RUN_ROOT"
stage=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
. "$lib/process-lock.sh"
. "$lib/offload-boot.sh"
. "$lib/native-l3-boot.sh"
. "$lib/vendor-guard.sh"
# The bounded drain uses this staged directory; verify it can source the
# same native runtime helper before attempting module insertion.
for f in "$stage/process-lock.sh" "$stage/offload-policy.sh" "$stage/offload-ecm.sh"; do
    [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ] || die 'incomplete lab kit'
done
staged=$(sha256sum "$stage/process-lock.sh") || die 'cannot hash lab helper'
installed=$(sha256sum "$lib/process-lock.sh") || die 'cannot hash runtime helper'
[ "${staged%% *}" = "${installed%% *}" ] || die 'runtime helper differs from lab kit'
. "$stage/offload-policy.sh"
. "$stage/offload-ecm.sh"
base=/sys/kernel/debug/ecm
redirect=/proc/sys/dev/nss/general/redirect
module=/lib/modules/4.4.60/ecm.ko
[ "$(uname -r)" = 4.4.60 ] || die 'unsupported kernel'
[ -f "$module" ] && [ ! -L "$module" ] || die 'stock ECM binary missing'
digest=$(sha256sum "$module") || die 'cannot hash ECM'
[ "${digest%% *}" = 92fb905d00b98b60e4797bf5b80a6c3b42bc0036b83868b2117c5ab01079db52 ] ||
    die 'unqualified ECM binary'
awk '$2=="/sys/kernel/debug" && $3=="debugfs"{n++}END{exit !(n==1)}' /proc/mounts ||
    die 'debugfs not mounted'
awk '$2=="/tp_data" && $3=="ubifs"{n++}END{exit !(n==1)}' /proc/mounts ||
    die 'persistent data not mounted'
lock="$run/ax53-network.lock"; arm="$run/gateway-failover.arm.pending"
identity=$(gf_identity "$$") || die 'cannot establish owner'
gf_lock_acquire "$lock" "$run/ax53-lock-recovery.lock" || die 'controller busy'
attempted=0; frozen=0
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    if [ "$attempted" = 1 ]; then
        # Once insertion was attempted, preserve isolation/guards until a
        # deliberate cold boot. Counters alone cannot prove hardware drain.
        echo ecm_lab_phase=final-drain
        if gf_ecm_drain_report "$stage" "$base" 5000 &&
            [ "$(gf_ecm_number "$redirect")" = 0 ]; then
            echo 'ECM counters drained; physical datapath still unqualified.'
            echo ecm_lab_final_counters=drained
        else
            echo ecm_lab_final_counters=unknown
            echo 'ECM state UNKNOWN; drain failed or module absent.' >&2
            rc=1
        fi
        echo 'Keep all production links disconnected; cold boot software-only before reconnecting.' >&2
        echo 'Network lock and arming freeze retained intentionally until cold boot.' >&2
    else
        if [ "$frozen" = 1 ] && [ -f "$arm" ] && [ ! -L "$arm" ] &&
            [ "$(cat "$arm")" = "$identity" ]; then rm -f "$arm" || rc=1; fi
        gf_lock_release "$lock" || rc=1
    fi
    printf 'ecm_lab_exit_rc=%s\n' "$rc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
[ -f "$data/config" ] && [ ! -L "$data/config" ] &&
    [ "$(sed -n 's/^mode=//p' "$data/config")" = disabled ] ||
    die 'disable failover before isolation trial'
[ "$(gf_offload_boot_read "$data/offload-boot.conf")" = software-only ] &&
    [ "$(gf_native_l3_boot_read "$data/native-l3-boot.conf")" = l2-only ] ||
    die 'software-only and l2-only boot policies required'
gf_journal_is "$data/journal" stable:NORMAL || die 'stable normal journal required'
[ "$(gf_lock_state "$run/gateway-failover.runner")" = absent ] || die 'monitor running'
for f in "$arm" "$run/gateway-failover.monitor-request" "$run/gateway-failover.monitor-active" \
    "$data/boot-desired.conf" "$data/control-boot.intent" "$data/control.pending" \
    "$data/vid1.pending" "$data/../managed-switch/transition.pending"; do
    [ ! -e "$f" ] && [ ! -L "$f" ] || die "pending owner: $f"
done
(set -C; printf '%s\n' "$identity" > "$arm") || die 'cannot freeze vendor writers'
frozen=1
start=$(gf_poll_now) || die 'clock unavailable'
until ax53_vendor_quiescent; do
    gf_poll_fresh "$start" 4000 && gf_sleep_ms 200 || die 'vendor writers not quiescent'
done
[ "$(gf_ecm_observe /proc/modules /sys/module "$base")" = ecm_observation=absent ] &&
    [ "$(gf_ecm_number "$redirect")" = 0 ] || die 'unexpected acceleration state'
# No automatic resumption after a trial. Preserve boot policy and invalidate
# the existing receipts using the same durable removal primitive.
gf_durable_remove "$data/lab-return.digest" &&
    gf_durable_remove "$data/commissioned.digest" || die 'cannot invalidate qualification'
# Record the exact lab identity before any attempted insertion. This is
# evidence only: never issue a commissioning or physical qualification receipt.
lab_boot=$(gf_boot_id_current) || die 'cannot read boot identity'
lab_build=$(sed -n 's/^build=//p' /etc/managed-switch-build) || die 'cannot read build'
case "$lab_build" in ''|*[!0-9]*) die 'invalid build identity';; esac
lab_commit=$(sed -n 's/^git_commit=//p' /etc/managed-switch-build) || die 'cannot read commit'
lab_tree=$(sed -n 's/^git_tree=//p' /etc/managed-switch-build) || die 'cannot read tree'
for revision in "$lab_commit" "$lab_tree"; do
    case "$revision" in ''|*[!0-9a-f]*) die 'invalid source identity';; esac
    [ "${#revision}" -eq 40 ] || die 'invalid source identity length'
done
printf 'ecm_lab_boot=%s\necm_lab_build=%s\necm_lab_kernel=%s\necm_lab_module_sha256=%s\necm_lab_git_commit=%s\necm_lab_git_tree=%s\n' \
    "$lab_boot" "$lab_build" "$(uname -r)" "${digest%% *}" "$lab_commit" "$lab_tree"
attempted=1
printf 'ecm_lab_seconds=%s\n' "$seconds"
echo ecm_lab_phase=initial-drain
# The stock loader uses front_end_selection=1 for NSS. Do not run the
# unrestricted stock start (which can also load SFE and enable Wi-Fi redirect).
# Insertion itself may briefly enable frontends; PHYSICAL isolation is required.
timeout -k 1 10 insmod "$module" front_end_selection=1 || die 'ECM insertion failed or timed out'
gf_ecm_drain_report "$stage" "$base" 5000 || die 'initial ECM suspension unverified'
[ "$(gf_ecm_number "$redirect")" = 0 ] || die 'unexpected redirect after insertion'
timeout -k 0.2 2 sh -c '
    . "$1/offload-policy.sh" || exit 1
    . "$1/offload-ecm.sh"
    gf_ecm_observe /proc/modules /sys/module /sys/kernel/debug/ecm
' sh "$stage" || die 'cannot observe loaded frontend'
if [ "$seconds" -gt 0 ]; then
    timeout -k 0.2 6 sh -c '
        . "$1/offload-policy.sh" || exit 1
        . "$1/offload-ecm.sh"
        gf_ecm_lab_resume_ipv4 /proc/modules /sys/module /sys/kernel/debug/ecm /proc/sys/dev/nss/general/redirect
    ' sh "$stage" || die 'IPv4 resume unverified'
    echo ecm_lab_phase=ipv4-trial
    printf 'IPv4 trial window: %s seconds (isolated test endpoints only)\n' "$seconds"
    trial_start=$(gf_poll_now) || die 'clock unavailable'
    printf 'ecm_lab_trial_start=%s\n' "$trial_start"
    budget=$((seconds*1000))
    while gf_poll_fresh "$trial_start" "$budget"; do
        printf 'trial_uptime=%s\n' "$(gf_poll_now)"
        timeout -k 0.2 2 sh -c '
            . "$1/offload-policy.sh" || exit 1
            . "$1/offload-ecm.sh"
            gf_ecm_lab_ipv4_report /proc/modules /sys/module /sys/kernel/debug/ecm /proc/sys/dev/nss/general/redirect
        ' sh "$stage" || die 'trial observation changed or unverified'
        gf_poll_fresh "$trial_start" "$budget" || break
        sleep 1
    done
    elapsed=$(_gf_poll_elapsed_ms "$trial_start") || die 'trial clock unverified'
    [ "$elapsed" -ge "$budget" ] || die 'trial clock unverified'
    printf 'ecm_lab_trial_elapsed_ms=%s\n' "$elapsed"
fi
# EXIT always attempts native suspension; never unload or reconnect here.
