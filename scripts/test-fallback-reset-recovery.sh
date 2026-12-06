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
echo 'OK: reset-recovery ordering and fail-closed unknown/partial fences (synthetic callbacks only)'
