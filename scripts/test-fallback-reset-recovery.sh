#!/bin/sh
# Exercise the explicit reset-recovery ordering with private callbacks.
# This proves software sequencing only, never ASIC ownership or safety.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
PLATFORM="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
python3 - "$PLATFORM" "$tmp/functions.sh" <<'PY'
from pathlib import Path
import sys
text=Path(sys.argv[1]).read_text()
start=text.index("fallback_reset_rebuild() {")
end=text.index("\nrequire_recovery() {",start)
profile=text[text.index("boot_recovery_profile() {"):start]
Path(sys.argv[2]).write_text(profile+text[start:end]+"\n")
PY
. "$tmp/functions.sh"
reject() { printf 'rejected: %s\n' "$*" >&2; return 1; }
LIB="$tmp/lib" RUN="$tmp/run" DATA="$tmp/data" GF_CONTROL_VID=99
QUAL="$tmp/qual"
export LIB RUN DATA GF_CONTROL_VID
mkdir -p "$LIB" "$RUN" "$DATA"
printf 'stable:FAILOVER\n' > "$DATA/journal"
cat > "$QUAL" <<'QUAL'
#!/bin/sh
case "$1" in
    control-vid) printf '%s\n' "${ALT_CONTROL:-99}";;
    verify-fallback-reset) printf 'gate\n' >> "$TRACE";;
    *) exit 1;;
esac
QUAL
chmod 0755 "$QUAL"
cat > "$LIB/rtl-ownership" <<'OWNER'
#!/bin/sh
[ "$1:$2" = audit-reset-state:99 ] || exit 2
printf 'audit\n' >> "$TRACE"
case "$AUDIT_STATE" in stock|vid1-cleared|vid1-tagged|primary|wan-fenced|lan-fenced|fenced|fallback) printf '%s\n' "$AUDIT_STATE";;
 *) printf '%s\n' unknown;;
esac
OWNER
chmod 0755 "$LIB/rtl-ownership"
export QUAL TRACE="$tmp/trace"
gf_control_load() { GF_CONTROL_VID=99; }
gf_l3_load() { :; }
boot_recovery_profile
[ "$control" = 99 ] && [ "$GF_CONTROL_VID" = 99 ]
ALT_CONTROL=100; export ALT_CONTROL
if boot_recovery_profile; then exit 1; fi
unset ALT_CONTROL
gf_lock_owned_by_ancestor() { :; }
gf_journal_is() { [ "$(cat "$1")" = "$2" ]; }
gf_journal_write() { printf '%s\n' "$2" > "$1"; }
record_step() { printf 'step:%s\n' "$1" >> "$TRACE"; }
vid1_maintenance() {
    [ "$1" = restore-fallback ] || return 1
    printf 'vid1\n' >> "$TRACE"
    case "$state" in stock|vid1-cleared|vid1-tagged) state=primary;; esac
}
rtl_fence() {
    [ "$state" = primary ] || return 1
    printf 'fence\n' >> "$TRACE"
    state=fenced
}
rtl_normalize_fence() {
    case "$state" in wan-fenced|lan-fenced) ;; *) return 1;; esac
    printf 'normalize\n' >> "$TRACE"
    state=fenced
}
rtl_enable_local_wan() {
    [ "$state" = fenced ] || return 1
    printf 'enable-wan\n' >> "$TRACE"
    state=fallback
}
rtl_verify() {
    RESULT=$state
    [ "$1" = fallback ] && [ "$state" = fallback ]
}
reset_case() {
    AUDIT_STATE=$1; export AUDIT_STATE
    state=$1
    printf 'stable:FAILOVER\n' > "$DATA/journal"
    : > "$TRACE"
    fallback_reset_rebuild
    [ "$RESULT" = fallback ]
    [ "$(cat "$DATA/journal")" = pending:takeover ]
    grep -qx gate "$TRACE"
    grep -qx audit "$TRACE"
}
reset_case stock
[ "$(cat "$TRACE" | grep -E '^(vid1|fence|enable-wan)$' | tr '\n' ' ')" = 'vid1 fence enable-wan ' ]
reset_case vid1-cleared
grep -qx vid1 "$TRACE"
reset_case primary
grep -qx fence "$TRACE"
reset_case wan-fenced
grep -qx normalize "$TRACE"
reset_case lan-fenced
grep -qx normalize "$TRACE"
reset_case fenced
grep -qx enable-wan "$TRACE"
reset_case fallback
! grep -Eq '^(vid1|fence|normalize|enable-wan)$' "$TRACE"
# Unknown/incomplete audit leaves the durable gateway journal and hardware
# untouched; failed fencing never proceeds to WAN attach.
AUDIT_STATE=unknown; export AUDIT_STATE
state=unknown
printf 'stable:FAILOVER\n' > "$DATA/journal"
: > "$TRACE"
if fallback_reset_rebuild; then exit 1; fi
[ "$(cat "$DATA/journal")" = stable:FAILOVER ]
! grep -q '^step:' "$TRACE"
state=fenced
rtl_fence() { return 1; }
AUDIT_STATE=primary; export AUDIT_STATE
printf 'stable:FAILOVER\n' > "$DATA/journal"
: > "$TRACE"
if fallback_reset_rebuild; then exit 1; fi
! grep -q '^enable-wan$' "$TRACE"
# Verify the real board-qualification gates without mocking vid1-maintenance-gate.
python3 - "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification" "$tmp/gates.sh" <<'PY'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
start = text.index("fallback_reset_gate() {")
maintenance = text.index("\nvid1_maintenance_gate() {", start)
end = text.index("\ncontrol_maintenance_gate() {", maintenance)
end2 = text.index("\nprepare_control_linux()", end)
Path(sys.argv[2]).write_text(text[start:end2] + "\n")
PY
(
    . "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/process-lock.sh"
    . "$tmp/gates.sh"
    GF_RUN_ROOT="$tmp/gate-run" DATA="$tmp/gate-data" GF_CONTROL_VID=99
    mkdir -p "$GF_RUN_ROOT/ax53-network.lock" "$DATA/../managed-switch" "$DATA"
    printf '12345 999\n' > "$GF_RUN_ROOT/ax53-network.lock/owner"
    printf '12345 999\n' > "$GF_RUN_ROOT/gateway-failover.arm.pending"
    printf 'mode=auto\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$DATA/config"
    printf 'pending:takeover\n' > "$DATA/journal"
    gf_lock_owned_by_ancestor() { :; }
    gf_lock_state() { echo absent; }
    gf_transaction_matches() { :; }
    gf_boot_id_changed() { :; }
    gf_control_load() { :; }
    control_profile_matches() { :; }
    gf_fallback_pending_state_valid() { :; }
    control_linux_absent() { :; }
    gf_l3_off() { :; }
    native_off() { :; }
    ax53_vendor_quiescent() { :; }
    gf_boot_id_current() { echo 22222222-2222-2222-2222-222222222222; }
    fallback_reset_gate l2-only
    [ ! -e "$DATA/commissioned.digest" ] && [ ! -e "$DATA/lab-return.digest" ]
    echo 'PASS: automatic reset gate accepts verified prior-boot transaction without human receipts'
    gf_lock_owned_by_ancestor() { :; }
    gf_lock_state() { echo absent; }
    printf 'mode=lab\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$DATA/config"
    printf 'pending:takeover\n' > "$DATA/journal"
    gf_lock_owned_by_ancestor() { :; }
    gf_lock_state() { echo absent; }
    gf_journal_normal_or_absent() { [ "$(cat "$1")" = stable:NORMAL ]; }
    control_intent() { echo none; }
    fallback_reset_gate() { :; }
    firmware_matches() { :; }
    gf_managed_profile_matches() { :; }
    control_linux_absent() { :; }
    gf_l3_off() { :; }
    native_off() { :; }
    ax53_vendor_quiescent() { :; }
    gf_vid1_owner_matches() { :; }
    gf_vid1_owner_current() { :; }
    gf_vid1_profile_digest() { echo digest; }
    layout_matches() { :; }
    vid1_maintenance_gate restore-fallback
    printf 'stable:FAILOVER\n' > "$DATA/journal"
    if vid1_maintenance_gate restore-fallback; then exit 1; fi
    printf 'mode=observe\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$DATA/config"
    printf 'stable:NORMAL\n' > "$DATA/journal"
    control_maintenance_gate install
    printf '99999 1\n' > "$GF_RUN_ROOT/gateway-failover.arm.pending"
    if control_maintenance_gate install; then exit 1; fi
    printf '12345 999\n' > "$GF_RUN_ROOT/gateway-failover.arm.pending"
    : > "$GF_RUN_ROOT/gateway-failover.monitor-active"
    if control_maintenance_gate install; then exit 1; fi
    rm "$GF_RUN_ROOT/gateway-failover.monitor-active"
)
echo 'OK: reset-recovery ordering and fail-closed unknown/partial fences (synthetic callbacks only)'
