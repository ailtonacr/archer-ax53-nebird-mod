#!/bin/sh
# Exercise the real boot-reconcile command with a reset ASIC and prior-boot owner.
# Driver readback and writes are private fixtures; no live interface is touched.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
SOURCE="$ROOT/mods/020-managed-switch-files"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

data="$tmp/data"
run="$tmp/run"
etc="$tmp/etc"
lib="$tmp/lib"
driver="$tmp/driver"
bin="$tmp/bin"
d="$data/gateway-failover"
managed="$data/managed-switch"
mkdir -p "$d" "$managed" "$run" "$etc/managed-switch" "$lib" "$driver" "$bin"

for name in control-profile.sh managed-profile.sh transaction-profile.sh \
    vid1-transition.sh control-autostart.sh disarmed-boot.sh process-lock.sh; do
    cp "$SOURCE/usr/lib/gateway-failover/$name" "$lib/$name"
done
cat > "$lib/vendor-guard.sh" <<'GUARD'
ax53_vendor_quiescent() { return 0; }
GUARD
cat > "$lib/board-qualification" <<'QUAL'
#!/bin/sh
case "$1" in
    verify-disarmed-boot-clean) exit 0;;
    *) echo "unexpected fixture qualification: $*" >&2; exit 1;;
esac
QUAL
chmod 0755 "$lib/board-qualification"
cat > "$bin/lock" <<'LOCK'
#!/bin/sh
exit 0
LOCK
cat > "$bin/logger" <<'LOGGER'
#!/bin/sh
printf '%s\n' "$*" >> "$MS_TRACE"
LOGGER
chmod 0755 "$bin/lock" "$bin/logger"

cli="$tmp/ax53-switch"
sed -e "s|/usr/lib/gateway-failover|$lib|g" \
    -e "s|/usr/lib/managed-switch/rtl-readback|$bin/rtl-readback|g" \
    "$SOURCE/usr/sbin/ax53-switch" > "$cli"
chmod 0755 "$cli"

cat > "$etc/managed-switch/default.conf" <<'DEFAULT'
enabled=0
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
DEFAULT
cp "$etc/managed-switch/default.conf" "$managed/config"
cat > "$managed/config" <<'CONFIG'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
CONFIG
cat > "$d/config" <<'POLICY'
mode=disabled
interval=1
fail_samples=3
recovery_samples=30
auto_return=0
POLICY
cat > "$d/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
BOARD
cp "$d/board.conf" "$d/control.profile"
printf 'stable:NORMAL\n' > "$d/journal"
old_boot=11111111-1111-1111-1111-111111111111
digest=$(GF_DATA_ROOT="$data" sh -c '. "$1/transaction-profile.sh"; . "$1/vid1-transition.sh"; gf_vid1_profile_digest "$2"' sh "$lib" "$d")
printf '99 install primary %s %s\n' "$digest" "$old_boot" > "$d/vid1.owner"

cat > "$tmp/reset.layout" <<'RESET'
vlan|1|196639|196639
vlan|2|0|0
vlan|3|0|0
vlan|4|0|0
vlan|5|0|0
vlan|4094|0|0
vlan|99|0|0
port|0|1|0|0
port|1|1|0|0
port|2|1|0|0
port|3|1|0|0
port|4|1|0|0
port|16|1|0|0
port|17|1|0|0
ingress|1961|223
RESET
cat > "$tmp/baseline.layout" <<'BASELINE'
vlan|1|196639|196639
vlan|2|65566|28
vlan|3|0|0
vlan|4|0|0
vlan|5|0|0
vlan|4094|3|1
vlan|99|0|0
port|0|4094|0|0
port|1|2|0|0
port|2|2|0|0
port|3|2|0|0
port|4|2|0|0
port|16|1|0|1
port|17|1|0|0
ingress|1961|223
BASELINE
cat > "$tmp/partial.layout" <<'PARTIAL'
vlan|1|196639|196639
vlan|2|0|0
vlan|3|0|0
vlan|4|0|0
vlan|5|0|0
vlan|4094|3|1
vlan|99|0|0
port|0|4094|0|0
port|1|2|0|0
port|2|1|0|0
port|3|1|0|0
port|4|1|0|0
port|16|1|0|1
port|17|1|0|0
ingress|1961|223
PARTIAL

cat > "$bin/rtl-readback" <<'READBACK'
#!/bin/sh
[ -f "$MS_RUN_ROOT/switch-set.lock" ] && [ ! -L "$MS_RUN_ROOT/switch-set.lock" ] ||
    { echo 'fixture: native lock missing before readback' >&2; exit 1; }
printf 'lock\n' >> "$MS_TRACE"
if [ -e "$MS_PARTIAL_ONCE" ]; then
    rm -f "$MS_PARTIAL_ONCE"
    cat "$MS_PARTIAL"
    exit 0
fi
if [ -e "$MS_ALLOW_BASELINE" ]; then
    cat "$MS_BASELINE"
    exit 0
fi
n=$(cat "$MS_READ_COUNT" 2>/dev/null || echo 0)
n=$((n+1))
printf '%s\n' "$n" > "$MS_READ_COUNT"
if [ "$n" -eq 1 ]; then
    cat "$MS_RESET"
    exit 0
fi
echo 'rtl-readback: fixture driver not ready' >&2
exit 75
READBACK
chmod 0755 "$bin/rtl-readback"

export MS_TP_DATA_ROOT="$data" MS_ETC_ROOT="$etc" MS_RUN_ROOT="$run"
export MS_LOCK_LIB="$lib/process-lock.sh" MS_DRIVER_ROOT="$driver"
export GF_DATA_ROOT="$data" GF_RUN_ROOT="$run" GF_LIB_ROOT="$lib"
export MS_TRACE="$tmp/trace" MS_READ_COUNT="$tmp/read-count"
export MS_ALLOW_BASELINE="$tmp/allow-baseline" MS_RESET="$tmp/reset.layout"
export MS_BASELINE="$tmp/baseline.layout" MS_PARTIAL="$tmp/partial.layout"
export MS_PARTIAL_ONCE="$tmp/partial-once" PATH="$bin:$PATH"
: > "$driver/vlan"
: > "$driver/port"

rc=0
sh "$cli" boot-reconcile >"$tmp/first.stdout" 2>"$tmp/first.stderr" || rc=$?
[ "$rc" -ne 0 ] || { echo "interrupted post-apply boot unexpectedly committed" >&2; exit 1; }
grep -q 'boot baseline readback unavailable; boot-reconcile intent and backup retained' "$tmp/first.stderr" ||
    { cat "$tmp/first.stderr" >&2; echo "missing exact exhausted-readback reason" >&2; exit 1; }
[ "$(cat "$d/journal")" = stable:NORMAL ]
[ -f "$managed/transition.pending" ] && grep -qx "boot-reconcile:$old_boot" "$managed/transition.pending"
[ ! -e "$d/vid1.owner" ] && [ ! -e "$d/control.profile" ]
[ -f "$d/recovery-boot-$old_boot/vid1.owner" ] && [ -f "$d/recovery-boot-$old_boot/control.profile" ]
[ "$(grep -c 'applied router-on-a-stick' "$tmp/trace")" -eq 1 ]
[ "$(grep -c '^lock$' "$tmp/trace")" -eq 4 ]

# On the next boot, the baseline readback proves apply already completed. The
# retained intent is finalized without applying the physical profile twice.
: > "$MS_ALLOW_BASELINE"
sh "$cli" boot-reconcile >"$tmp/retry.stdout" 2>"$tmp/retry.stderr" ||
    { cat "$tmp/retry.stderr" >&2; exit 1; }
[ ! -e "$managed/transition.pending" ]
[ "$(cat "$d/journal")" = stable:NORMAL ]
[ "$(grep -c 'applied router-on-a-stick' "$tmp/trace")" -eq 1 ]
[ "$(grep -c '^lock$' "$tmp/trace")" -eq 6 ]
[ -f "$run/switch-set.lock" ]

# Simulate power loss after the WAN PVID/VLAN were programmed but before LAN
# access PVIDs. The exact journaled apply prefix is recognized and re-applied.
printf 'boot-reconcile:%s\n' "$old_boot" > "$managed/transition.pending"
: > "$MS_PARTIAL_ONCE"
sh "$cli" boot-reconcile >"$tmp/partial.stdout" 2>"$tmp/partial.stderr" ||
    { cat "$tmp/partial.stderr" >&2; exit 1; }
[ ! -e "$managed/transition.pending" ]
[ "$(cat "$d/journal")" = stable:NORMAL ]
[ "$(grep -c 'applied router-on-a-stick' "$tmp/trace")" -eq 2 ]
[ "$(grep -c '^lock$' "$tmp/trace")" -eq 8 ]

# An unrecognized partial state is not "repaired" by assuming reset. Keep the
# durable intent and archived owner, and do not issue another ASIC write.
sed 's/vlan|2|0|0/vlan|2|1|1/' "$tmp/reset.layout" > "$tmp/unknown.layout"
export MS_PARTIAL="$tmp/unknown.layout"
printf 'boot-reconcile:%s\n' "$old_boot" > "$managed/transition.pending"
: > "$MS_PARTIAL_ONCE"
rc=0
sh "$cli" boot-reconcile >"$tmp/unknown.stdout" 2>"$tmp/unknown.stderr" || rc=$?
[ "$rc" -ne 0 ]
grep -q 'unknown ASIC state during boot-reconcile; WAN/PHY remain blocked' "$tmp/unknown.stderr"
[ -f "$managed/transition.pending" ]
[ -f "$d/recovery-boot-$old_boot/vid1.owner" ]
[ "$(grep -c 'applied router-on-a-stick' "$tmp/trace")" -eq 2 ]
[ ! -e "$run/gateway-failover.monitor-request" ] && [ ! -e "$run/ax53-fallback/dnsmasq.conf" ]

echo "OK: real boot-reconcile CLI, reset+previous owner, native lock before readback, bounded retry and idempotent partial/post-apply recovery"
