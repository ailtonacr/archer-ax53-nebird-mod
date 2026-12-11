#!/bin/sh
# Synthetic paths only. No stock commands, real lock recovery or network writes.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/process-lock.sh"
. "$LIB/vendor-guard.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
export GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$LIB"
d="$GF_DATA_ROOT/gateway-failover"
m="$GF_DATA_ROOT/managed-switch/config"
r="$GF_RUN_ROOT/gateway-failover.vendor"
mkdir -p "$d" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT"
ax53_vendor_allowed
printf 'mode=disabled\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$d/config"
printf 'enabled=0\n' > "$m"
ax53_vendor_allowed
for f in "$d/control.profile" "$d/control.pending" "$d/vid1.pending" "$d/config" "$m"; do
    if [ -f "$f" ]; then mv "$f" "$f.saved"; fi
    ln -s "$tmp/missing" "$f"
    if [ "$f" = "$d/control.profile" ]; then
        if ax53_vendor_vlan_allowed; then exit 1; fi
    else
        if ax53_vendor_allowed; then exit 1; fi
    fi
    rm "$f"
    if [ -f "$f.saved" ]; then mv "$f.saved" "$f"; fi
done
printf '%s\n' 'unresolved migration' > "$d/vid1.pending"
if ax53_vendor_allowed || ax53_vendor_vlan_allowed; then exit 1; fi
rm "$d/vid1.pending"
for kind in regular symlink; do
    if [ "$kind" = regular ]; then : > "$d/vid1.owner"; else ln -s "$tmp/missing" "$d/vid1.owner"; fi
    if ax53_vendor_vlan_allowed; then exit 1; fi
    rm "$d/vid1.owner"
done
printf 'enabled=0\nenabled=1\n' > "$m"
if ax53_vendor_allowed; then exit 1; fi
printf 'enabled=1\n' > "$m"
ln -s "$tmp/missing" "$r"
if ax53_vendor_allowed; then exit 1; fi
if ax53_vendor_quiescent; then exit 1; fi
rm "$r"
mkdir "$r"
ln -s "$tmp/missing" "$r/2147483647.1"
if ax53_vendor_quiescent; then exit 1; fi
rm "$r/2147483647.1"
mkdir "$r/2147483647.1"
ax53_vendor_quiescent
mkdir "$r/123"
if ax53_vendor_quiescent; then exit 1; fi
rmdir "$r/123"
ax53_vendor_allowed
if ax53_vendor_quiescent; then exit 1; fi
# Exact foreground/async callback contracts without executing vendor commands.
mock_callback() { printf '%s\n' "$1" > "$tmp/callback"; return 7; }
rc=0
ax53_vendor_callback l3 mock_callback managed || rc=$?
[ "$rc" -eq 7 ] && grep -qx managed "$tmp/callback"
printf 'enabled=0\n' > "$m"
rm "$tmp/callback"
ax53_vendor_callback l3 mock_callback stock
rc=0; wait "$!" || rc=$?
[ "$rc" -eq 7 ] && grep -qx stock "$tmp/callback"
printf 'enabled=1\nenabled=0\n' > "$m"
if ax53_vendor_callback l3 mock_callback invalid; then exit 1; fi
grep -qx stock "$tmp/callback"
printf 'enabled=1\n' > "$m"
touch "$d/control.profile"
if ax53_vendor_callback vlan mock_callback invalid; then exit 1; fi
rm "$d/control.profile"
touch "$GF_RUN_ROOT/gateway-failover.arm.pending"
if ax53_vendor_callback l3 mock_callback invalid; then exit 1; fi
rm "$GF_RUN_ROOT/gateway-failover.arm.pending"
grep -qx stock "$tmp/callback"
# Recovery itself must exclude newly entering vendor writers in both modes.
for enabled in 0 1; do
    printf 'enabled=%s\n' "$enabled" > "$m"
    for kind in directory symlink; do
        if [ "$kind" = directory ]; then mkdir "$GF_RUN_ROOT/ax53-lock-recovery.lock"
        else ln -s "$tmp/missing" "$GF_RUN_ROOT/ax53-lock-recovery.lock"; fi
        if ax53_vendor_allowed || ax53_vendor_vlan_allowed; then exit 1; fi
        if [ "$kind" = directory ]; then rmdir "$GF_RUN_ROOT/ax53-lock-recovery.lock"
        else rm "$GF_RUN_ROOT/ax53-lock-recovery.lock"; fi
    done
done
# Broken maintenance locks and malformed ownership records remain blocked.
lock="$GF_RUN_ROOT/test.lock"
maint="$GF_RUN_ROOT/maintenance.lock"
ln -s "$tmp/missing" "$maint"
if gf_lock_acquire "$lock" "$maint"; then exit 1; fi
rm "$maint"
gf_lock_acquire "$lock" "$maint"
[ "$(gf_lock_state "$lock")" = live ]
cp "$lock/owner" "$tmp/owner"
printf 'extra\n' >> "$lock/owner"
[ "$(gf_lock_state "$lock")" = unknown ]
if gf_lock_release "$lock"; then exit 1; fi
cp "$tmp/owner" "$lock/owner"
# Under set -uf (used by ax53-switch), gf_lock_state must still detect extra objects.
: > "$lock/unexpected"
[ "$( (set -uf; gf_lock_state "$lock") )" = unknown ]
rm "$lock/unexpected"
gf_lock_release "$lock"
# Failing post-admission check must not leak a newly created lease directory.
rm -rf "$r"
printf 'enabled=1\n' > "$m"
(
    ax53_vendor_policy_allows() {
        if [ -d "$r/$$."* ]; then return 1; fi
        return 0
    }
    if ax53_vendor_allowed; then exit 1; fi
)
[ ! -e "$r" ] || [ -z "$(ls -A "$r" 2>/dev/null)" ]
echo 'OK: fail-closed vendor guards, lease records and lock ownership'
