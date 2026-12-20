#!/bin/sh
# Exercise the real CLI using a disposable configuration and a fake adapter.
# Never access the actual driver, firewall, network or private operator key.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
umask 077
export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$tmp/lib"
d="$GF_DATA_ROOT/gateway-failover"
mkdir -p "$GF_LIB_ROOT" "$GF_RUN_ROOT"
cp -R "$LIB/"* "$GF_LIB_ROOT/"
. "$LIB/process-lock.sh"
. "$LIB/control-profile.sh"
. "$LIB/vid1-transition.sh"
. "$LIB/transaction-profile.sh"
. "$LIB/control-autostart.sh"
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
cat > "$GF_LIB_ROOT/board-adapter" <<'MOCK'
#!/bin/sh
set -eu
d="$GF_DATA_ROOT/gateway-failover"
. "$GF_LIB_ROOT/process-lock.sh"
. "$GF_LIB_ROOT/control-profile.sh"
. "$GF_LIB_ROOT/vid1-transition.sh"
. "$GF_LIB_ROOT/transaction-profile.sh"
case "$1" in
    preflight|preflight-local)
        [ -f "$d/control.profile" ] ;;
    install-vid1)
        [ -f "$d/control-boot.intent" ] &&
            [ -f "$GF_RUN_ROOT/gateway-failover.arm.pending" ] || exit 1
        [ ! -f "$d/vid1.owner" ] || exit 1
        gf_control_load "$d/board.conf"
        printf '%s install primary %s %s\n' "$GF_CONTROL_VID" "$(gf_vid1_profile_digest "$d")" "$(gf_boot_id_current)" > "$d/vid1.owner"
        printf 'asic\n' >> "$GF_DATA_ROOT/trace";;
    prepare-control-linux)
        [ -f "$d/vid1.owner" ] &&
            [ -f "$d/control-boot.intent" ] || exit 1
        cp "$d/board.conf" "$d/control.profile"
        printf 'linux\n' >> "$GF_DATA_ROOT/trace";;
    probe-primary)
        [ -f "$d/control.profile" ] || exit 1
        echo healthy;;
    verify-return)
        [ -f "$GF_RUN_ROOT/gateway-failover.arm.pending" ] ;;
    *) exit 1;;
esac
MOCK
chmod +x "$GF_LIB_ROOT/board-adapter"
sh "$CLI" boot-control
[ ! -e "$GF_DATA_ROOT/trace" ] && [ ! -e "$d/control-autostart.conf" ]
mkdir -p "$GF_DATA_ROOT/managed-switch"
cat > "$GF_DATA_ROOT/managed-switch/config" <<'CONFIG'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
CONFIG
cat > "$d/board.conf" <<'CONFIG'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
CONFIG
cat > "$d/platform.conf" <<'CONFIG'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
CONFIG
# Public synthetic test vector; no production credentials.
printf '%064d\n' 123 > "$d/control.key"
cp "$d/control.key" "$tmp/key-before"
printf 'mode=l2-only\n' > "$d/native-l3-boot.conf"
printf 'mode=software-only\n' > "$d/offload-boot.conf"
reject sh "$CLI" boot-control
[ ! -f "$d/control-autostart.conf" ]
gf_boot_id_record "$GF_RUN_ROOT/ax53-managed-switch.boot-ready"
# First enrollment of local transport also does not require a key.
mv "$d/control.key" "$tmp/key-held"
sh "$CLI" boot-control
[ ! -e "$d/control.key" ]
mv "$tmp/key-held" "$d/control.key"
[ ! -e "$GF_RUN_ROOT/ax53-phy.boot-ready" ]
gf_boot_id_record "$GF_RUN_ROOT/ax53-phy.boot-ready"
[ "$(cat "$GF_DATA_ROOT/trace")" = "$(printf 'asic\nlinux')" ]
[ "$(gf_control_autostart_read "$d/control-autostart.conf")" = managed ]
[ "$(cat "$d/wan-led.conf")" = enabled ]
grep -qx 'mode=observe' "$d/config"
cmp -s "$tmp/key-before" "$d/control.key"
[ ! -e "$d/control-boot.intent" ] && [ ! -e "$GF_RUN_ROOT/gateway-failover.arm.pending" ]
sh "$CLI" boot-control
[ "$(wc -l < "$GF_DATA_ROOT/trace")" -eq 2 ]
# The NORMAL L2 boot is independent of key validity, and a boot intent
# must not become invalid just because the authentication key rotates.
digest_before=$(gf_control_boot_digest "$d")
mv "$d/control.key" "$tmp/key-held"
sh "$CLI" boot-control
[ "$(gf_control_boot_digest "$d")" = "$digest_before" ]
[ "$(wc -l < "$GF_DATA_ROOT/trace")" -eq 2 ]
[ ! -e "$d/control.key" ]
mv "$tmp/key-held" "$d/control.key"
# Observe must obtain and release the freeze for a real qualified sample.
sh "$CLI" tick-observe
grep -q 'healthy' "$GF_RUN_ROOT/gateway-failover.state"
[ ! -e "$GF_RUN_ROOT/gateway-failover.arm.pending" ]
sh "$CLI" status | grep -qx adapter=unverified
sh "$CLI" status --verify | grep -qx adapter=qualified
[ ! -e "$GF_RUN_ROOT/gateway-failover.arm.pending" ] && [ ! -e "$GF_RUN_ROOT/ax53-network.lock" ]
# Explicit disabled and stock LED selections survive future starts.
sh "$CLI" set-disabled
sh "$CLI" set-wan-led-policy stock --confirmed-local-lab
sh "$CLI" boot-control
grep -qx mode=disabled "$d/config"
[ ! -e "$d/wan-led.conf" ]
# Manual control preference never auto-enrolls or rewrites key.
sh "$CLI" set-control-boot-policy manual
sh "$CLI" boot-control
[ "$(wc -l < "$GF_DATA_ROOT/trace")" -eq 2 ]
# Armed state is not implicitly disarmed or authorized.
sh "$CLI" set-control-boot-policy managed
sed 's/^mode=disabled/mode=auto/' "$d/config" > "$tmp/c"
mv "$tmp/c" "$d/config"
reject sh "$CLI" boot-control
grep -qx mode=auto "$d/config"
[ "$(wc -l < "$GF_DATA_ROOT/trace")" -eq 2 ]
# Legacy ABI migration preserves the exact old board config, key and address;
# mock only the immutable board driver check, never the parser.
mkdir "$tmp/legacy"
sed 's/^board_abi=.*/firmware_sha256=0000000000000000000000000000000000000000000000000000000000000000/' "$d/board.conf" > "$tmp/legacy/board.conf"
cp "$tmp/legacy/board.conf" "$tmp/board-before"
gf_board_runtime_abi_ok() { return 0; }
gf_control_migrate_board_abi "$tmp/legacy"
cmp -s "$tmp/board-before" "$tmp/legacy/board.conf.legacy"
grep -qx board_abi=ax53-v1-rtl8367s-1 "$tmp/legacy/board.conf"
gf_control_migrate_board_abi "$tmp/legacy"
cp "$tmp/board-before" "$tmp/legacy/board.conf"
: > "$tmp/legacy/vid1.owner"
reject gf_control_migrate_board_abi "$tmp/legacy"
cmp -s "$tmp/board-before" "$tmp/legacy/board.conf"
echo 'PASS: automatic control boot, durable enrollment, ABI migration, idempotence, observe freeze and explicit policy preservation'

# Rebuild a prior NORMAL armed policy with synthetic prior-boot ownership.
# The policy resumes after verified L2/control/PHY recovery without a human receipt.
sh "$CLI" set-disabled || :
sed 's/^mode=.*/mode=auto/' "$d/config" > "$tmp/armed-policy"
cp "$tmp/armed-policy" "$d/config"
printf 'stable:NORMAL\n' > "$d/journal"
printf '99 install primary %s %s\n' "$(gf_vid1_profile_digest "$d")" 12345678-1234-1234-1234-123456789abc > "$d/vid1.owner"
sh "$CLI" boot-policy-stage
cmp -s "$tmp/armed-policy" "$d/boot-desired.conf"
grep -qx mode=observe "$d/config"
[ ! -e "$d/commissioned.digest" ] && [ ! -e "$d/lab-return.digest" ]
gf_boot_id_record "$GF_RUN_ROOT/ax53-managed-switch.boot-ready"
gf_boot_id_record "$GF_RUN_ROOT/ax53-phy.boot-ready"
sh "$CLI" boot-policy-resume
cmp -s "$tmp/armed-policy" "$d/config"
[ ! -e "$d/boot-desired.conf" ]
[ ! -e "$d/commissioned.digest" ] && [ ! -e "$d/lab-return.digest" ]

# run-auto performs a real policy tick without receipts. The fixture sleep
# disables auto after that tick so the foreground legacy runner exits cleanly.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/sleep" <<'SLEEP'
#!/bin/sh
d="$GF_DATA_ROOT/gateway-failover"
sed 's/^mode=auto$/mode=disabled/' "$d/config" > "$d/config.next"
mv "$d/config.next" "$d/config"
SLEEP
chmod +x "$tmp/bin/sleep"
PATH="$tmp/bin:$PATH" sh "$CLI" run-auto
grep -qx mode=disabled "$d/config"
[ ! -e "$d/commissioned.digest" ] && [ ! -e "$d/lab-return.digest" ]
echo 'PASS: saved NORMAL auto policy and run-auto resume without receipts'

# An explicit disabled choice is not revived by boot or gateway init start.
sh "$CLI" set-disabled
sed "s|^CLI=.*|CLI=$CLI|" \
    "$ROOT/mods/020-managed-switch-files/etc/init.d/gateway-failover" > "$tmp/gateway-init"
. "$tmp/gateway-init"
start boot
grep -qx mode=disabled "$d/config"
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ]
echo 'PASS: disabled remains disabled across boot-policy and init start'

# Automatic FAILOVER / interrupted-transition boot recovery:
# pre-PHY fencing, DHCP 360s safety wait (exit 75), and L3/monitoring resumption.
cat > "$GF_LIB_ROOT/board-adapter" <<'MOCK2'
#!/bin/sh
set -eu
d="$GF_DATA_ROOT/gateway-failover"
. "$GF_LIB_ROOT/process-lock.sh"
. "$GF_LIB_ROOT/control-profile.sh"
. "$GF_LIB_ROOT/vid1-transition.sh"
. "$GF_LIB_ROOT/transaction-profile.sh"
case "$1" in
    preflight|preflight-local)
        [ -f "$d/control.profile" ] && [ -f "$d/control-linux.marker" ] && [ -f "$d/fenced.marker" ] ;;
    rebuild-fallback-reset-prephy)
        [ -f "$GF_RUN_ROOT/gateway-failover.arm.pending" ] || exit 1
        gf_control_load "$d/board.conf"
        printf 'pending:takeover\n' > "$d/journal"
        printf '%s install primary %s %s\n' "$GF_CONTROL_VID" "$(gf_vid1_profile_digest "$d")" "$(gf_boot_id_current)" > "$d/vid1.owner"
        : > "$d/fenced.marker"
        printf 'fence-prephy\n' >> "$GF_DATA_ROOT/fb-trace";;
    restore-control-boot)
        [ -f "$d/fenced.marker" ] || exit 1
        cp "$d/board.conf" "$d/control.profile"
        : > "$d/control-linux.marker"
        printf 'control-boot\n' >> "$GF_DATA_ROOT/fb-trace";;
    cleanup-control-boot) exit 0;;
    verify-fenced) [ -f "$d/fenced.marker" ];;
    rebuild-fallback-l3)
        [ -f "$d/fenced.marker" ] || exit 1
        : > "$d/l3.marker"
        printf 'l3-rebuilt\n' >> "$GF_DATA_ROOT/fb-trace";;
    verify-takeover) [ -f "$d/fenced.marker" ] && [ -f "$d/l3.marker" ];;
    *) exit 1;;
esac
MOCK2
chmod +x "$GF_LIB_ROOT/board-adapter"
# Exercise auto recovery without manual receipts while retaining exact
# transaction-seal, boot ID, pre-PHY fence, control restore and DHCP holdoff.
. "$LIB/vendor-guard.sh"
sed 's/^mode=.*/mode=auto/' "$d/config" > "$tmp/auto-policy"
cp "$tmp/auto-policy" "$d/config"
rm -f "$d/commissioned.digest" "$d/lab-return.digest"
cp "$d/board.conf" "$d/control.profile"
rm -f "$d/control-linux.marker" "$d/fenced.marker" "$d/l3.marker" "$GF_DATA_ROOT/fb-trace" \
    "$GF_RUN_ROOT/ax53-managed-switch.boot-ready" "$GF_RUN_ROOT/ax53-phy.boot-ready"
printf 'pending:return\n' > "$d/journal"
printf '99 install primary %s %s\n' "$(gf_vid1_profile_digest "$d")" 12345678-1234-1234-1234-123456789abc > "$d/vid1.owner"
# Without a valid transaction.seal, netifd boot, boot-policy-stage and boot-fallback-fence MUST fail closed.
reject ax53_vendor_fallback_netifd_boot_allowed
reject sh "$CLI" boot-policy-stage
reject sh "$CLI" boot-fallback-fence
# Stage a valid prior-boot transaction snapshot.
cp "$d/platform.conf" "$d/transaction.profile"
cp "$d/board.conf" "$d/transaction.board"
cp "$GF_DATA_ROOT/managed-switch/config" "$d/transaction.managed"
printf '12345678-1234-1234-1234-123456789abc\n' > "$d/transaction.boot"
gf_txn_digest "$d" > "$d/transaction.seal"
# P0: Pre-PHY netifd boot is allowed ONLY before managed-switch/PHY boot-ready,
# while all conflicting stock writers and hotplugs remain blocked.
ax53_vendor_fallback_netifd_boot_allowed
reject ax53_vendor_policy_allows
reject ax53_vendor_allowed
reject ax53_vendor_vlan_allowed
# Now boot-policy-stage defers cleanly and boot-fallback-fence fences pre-PHY.
sh "$CLI" boot-policy-stage
sh "$CLI" boot-fallback-fence
[ "$(cat "$GF_DATA_ROOT/fb-trace")" = "$(printf 'fence-prephy\ncontrol-boot')" ]
[ "$(cat "$d/journal")" = pending:takeover ]
gf_boot_id_record "$GF_RUN_ROOT/ax53-managed-switch.boot-ready"
# Once managed-switch boot-ready is published, pre-PHY netifd boot gate closes.
reject ax53_vendor_fallback_netifd_boot_allowed
# boot-control is an idempotent no-op after pre-PHY fallback fence.
sh "$CLI" boot-control
gf_boot_id_record "$GF_RUN_ROOT/ax53-phy.boot-ready"
# Auto fallback monitor admission does not consult manual lab receipts.
sh "$CLI" boot-fallback-pending
sh "$CLI" request-fallback-boot-monitor
[ "$(cat "$GF_RUN_ROOT/gateway-failover.monitor-request")" = auto ]
[ ! -e "$d/l3.marker" ]
# Before 360s uptime, boot-fallback-l3 returns exit code 75 (DHCP safety wait).
printf '120.50 100.00\n' > "$tmp/clock"
rc=0
GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3 || rc=$?
[ "$rc" -eq 75 ]
[ ! -e "$d/l3.marker" ]
# At >= 360s uptime, boot-fallback-l3 rebuilds L3/DHCP, writes stable:FAILOVER,
# and commits transaction.boot to current boot.
printf '361.25 300.00\n' > "$tmp/clock"
GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3
[ "$(cat "$d/journal")" = stable:FAILOVER ]
[ -f "$d/l3.marker" ]
[ "$(cat "$d/transaction.boot")" = "$(gf_boot_id_current)" ]
grep -q '^FAILOVER ' "$GF_RUN_ROOT/gateway-failover.state"
sh "$CLI" stop-monitor
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ]
reject sh "$CLI" boot-fallback-pending
# P1 (transactional crash #1): crash AFTER rebuild-fallback-l3, BEFORE stable:FAILOVER.
printf 'pending:takeover\n' > "$d/journal"
printf '12345678-1234-1234-1234-123456789abc\n' > "$d/transaction.boot"
sh "$CLI" boot-fallback-pending
before_lines=$(wc -l < "$GF_DATA_ROOT/fb-trace")
GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3
[ "$(wc -l < "$GF_DATA_ROOT/fb-trace")" -eq "$before_lines" ]
[ "$(cat "$d/journal")" = stable:FAILOVER ]
[ "$(cat "$d/transaction.boot")" = "$(gf_boot_id_current)" ]
# P1 (transactional crash #2): crash AFTER stable:FAILOVER, BEFORE transaction.boot commit.
printf '12345678-1234-1234-1234-123456789abc\n' > "$d/transaction.boot"
sh "$CLI" boot-fallback-pending
GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3
[ "$(cat "$d/transaction.boot")" = "$(gf_boot_id_current)" ]
# Never trust stable:FAILOVER if live verify-takeover fails.
printf '12345678-1234-1234-1234-123456789abc\n' > "$d/transaction.boot"
rm -f "$d/l3.marker"
reject env GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3
[ "$(cat "$d/transaction.boot")" = 12345678-1234-1234-1234-123456789abc ]
# Tampered platform.conf (seal mismatch) must fail closed, and control.key is untouched.
cp "$d/platform.conf" "$tmp/plat-orig"
printf '# tamper\n' >> "$d/platform.conf"
reject sh "$CLI" boot-fallback-pending
reject env GF_CLOCK_FILE="$tmp/clock" sh "$CLI" boot-fallback-l3
cp "$tmp/plat-orig" "$d/platform.conf"
cmp -s "$tmp/key-before" "$d/control.key"
echo 'PASS: P0 pre-PHY auto fallback recovery without receipts and transactional journal/boot consistency'

# Multi-boot 3-UUID consecutive power-loss regressions (Boot A -> Boot B -> Boot C),
# wiping volatile /var/run state between boots and exercising real vendor-guard
# and transaction-profile validators.
boot_a=11111111-1111-1111-1111-111111111111
boot_b=22222222-2222-2222-2222-222222222222
boot_c=$(gf_boot_id_current)
digest=$(gf_vid1_profile_digest "$d")
cp "$d/board.conf" "$d/control.profile"
cp "$d/platform.conf" "$d/transaction.profile"
cp "$d/board.conf" "$d/transaction.board"
cp "$GF_DATA_ROOT/managed-switch/config" "$d/transaction.managed"
gf_txn_digest "$d" > "$d/transaction.seal"
# Scenario 1: Boot B interrupted mid-ASIC rebuild leaving vid1.pending.
rm -rf "$GF_RUN_ROOT"/*
printf '%s\n' "$boot_a" > "$d/transaction.boot"
printf 'pending:takeover\n' > "$d/journal"
printf 'pending:takeover reset-vid1-start\n' > "$d/transaction.step"
printf '99 install primary %s %s\n' "$digest" "$boot_a" > "$d/vid1.owner"
printf '99 install vid1-cleared %s %s\n' "$digest" "$boot_b" > "$d/vid1.pending"
rm -f "$d/control.pending" "$d/control-linux.marker" "$d/fenced.marker" "$d/l3.marker"
ax53_vendor_fallback_netifd_boot_allowed
reject ax53_vendor_allowed
reject ax53_vendor_vlan_allowed
gf_fallback_pending_state_valid "$d" "$boot_c" pre-phy
gf_fallback_pending_state_valid "$d" "$boot_c" reset-gate
sh "$CLI" boot-policy-stage
# Reject invalid/foreign vid1.pending (remove, bad digest, bad step, symlink).
printf '99 remove primary %s %s\n' "$digest" "$boot_b" > "$d/vid1.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
reject gf_fallback_pending_state_valid "$d" "$boot_c" reset-gate
printf '99 install vid1-cleared %064d %s\n' 9 "$boot_b" > "$d/vid1.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
printf '99 install vid1-cleared %s %s\n' "$digest" "$boot_b" > "$d/vid1.pending"
printf 'pending:takeover snapshot-profile\n' > "$d/transaction.step"
reject ax53_vendor_fallback_netifd_boot_allowed
rm -f "$d/vid1.pending"
ln -s "$d/vid1.owner" "$d/vid1.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
rm -f "$d/vid1.pending"
# Scenario 2: Boot B interrupted mid-control restore leaving control.pending=boot.
rm -rf "$GF_RUN_ROOT"/*
printf 'pending:takeover reset-direct-fallback\n' > "$d/transaction.step"
printf '99 install primary %s %s\n' "$digest" "$boot_b" > "$d/vid1.owner"
printf 'boot\n' > "$d/control.pending"
ax53_vendor_fallback_netifd_boot_allowed
reject ax53_vendor_allowed
gf_fallback_pending_state_valid "$d" "$boot_c" pre-phy
gf_fallback_pending_state_valid "$d" "$boot_c" reset-gate
sh "$CLI" boot-policy-stage
# Reject non-boot or symlink control.pending.
printf 'install\n' > "$d/control.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
printf 'remove\n' > "$d/control.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
rm -f "$d/control.pending"
ln -s "$d/board.conf" "$d/control.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
rm -f "$d/control.pending"
# Scenario 3: 3-UUID Boot B wrote stable:FAILOVER then lost power before transaction.boot update.
rm -rf "$GF_RUN_ROOT"/*
printf '%s\n' "$boot_a" > "$d/transaction.boot"
printf 'stable:FAILOVER\n' > "$d/journal"
printf 'pending:takeover rebuild-fallback-l3\n' > "$d/transaction.step"
printf '99 install primary %s %s\n' "$digest" "$boot_b" > "$d/vid1.owner"
ax53_vendor_fallback_netifd_boot_allowed
reject ax53_vendor_allowed
gf_fallback_pending_state_valid "$d" "$boot_c" pre-phy
gf_fallback_pending_state_valid "$d" "$boot_c" reset-gate
sh "$CLI" boot-policy-stage
# Reject 3-UUID stable:FAILOVER without exact rebuild-fallback-l3 step or with stray vid1.pending.
printf 'pending:takeover reset-direct-fallback\n' > "$d/transaction.step"
reject ax53_vendor_fallback_netifd_boot_allowed
reject gf_fallback_pending_state_valid "$d" "$boot_c" reset-gate
printf 'pending:takeover rebuild-fallback-l3\n' > "$d/transaction.step"
printf '99 install primary %s %s\n' "$digest" "$boot_b" > "$d/vid1.pending"
reject ax53_vendor_fallback_netifd_boot_allowed
rm -f "$d/vid1.pending"
# Complete Boot C pre-PHY fencing from the 3-UUID stable:FAILOVER state.
sh "$CLI" boot-fallback-fence
[ "$(cat "$d/journal")" = pending:takeover ]
cmp -s "$tmp/key-before" "$d/control.key"
echo 'PASS: 3-UUID consecutive power-loss regressions (vid1.pending, control.pending=boot, stable:FAILOVER pre-commit)'

# Build11 regressions: iproute2 trailing-space parsers, admin lock priority,
# structured transition diagnostics, and monotonic boot timing log.
. "$LIB/platform-l3.sh"
gf_l3_load "$d/platform.conf"
real_rules=$(printf '0:\tfrom all lookup local \n10305:\tfrom 172.24.0.2 to 1.1.1.1 lookup 204 \n10306:\tfrom 172.24.0.2 to 8.8.8.8 lookup 204 \n32766:\tfrom all lookup main \n32767:\tfrom all lookup default \n')
gf_policy_precedence "$real_rules"
bad_rule0=$(printf '0:\tfrom all lookup local extra \n32766:\tfrom all lookup main \n')
reject gf_policy_precedence "$bad_rule0"
bad_prio=$(printf '0:\tfrom all lookup local \n5000:\tfrom all lookup main \n')
reject gf_policy_precedence "$bad_prio"
bad_table=$(printf '0:\tfrom all lookup local \n20000:\tfrom all lookup 203 \n')
reject gf_policy_precedence "$bad_table"
# Route table verification with iproute2 trailing spaces.
gf_rules_read() {
    printf '0:\tfrom all lookup local \n10303:\tfrom 172.24.0.0/24 lookup 203 \n10304:\tfrom 192.168.0.250 lookup 203 \n32766:\tfrom all lookup main \n'
}
gf_table_read() {
    printf 'default via 192.168.0.1 dev eth1.4094 \n192.168.0.0/24 dev eth1.4094 scope link \n172.24.0.0/24 dev br-lan scope link \n'
}
gf_routing_verify
gf_table_read() {
    printf 'default via 192.168.0.1 dev eth1.4094 extra \n192.168.0.0/24 dev eth1.4094 scope link \n172.24.0.0/24 dev br-lan scope link \n'
}
reject gf_routing_verify
# Admin lock priority: live admin marker makes supervised tick yield without grabbing lock,
# and stop-monitor waits cleanly for a brief live lock holder instead of starving.
rm -rf "$GF_RUN_ROOT"/*
gf_identity "$$" > "$GF_RUN_ROOT/ax53-admin.waiting.$$"
gf_admin_waiting_present "$GF_RUN_ROOT"
rm -f "$GF_RUN_ROOT/ax53-admin.waiting.$$"
reject gf_admin_waiting_present "$GF_RUN_ROOT"
printf 'observe\n' > "$GF_RUN_ROOT/gateway-failover.monitor-request"
(
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/ax53-lock-recovery.lock"
    sleep 1
    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
) &
holder=$!
sleep 0.2 2>/dev/null || :
sh "$CLI" stop-monitor
wait "$holder"
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ]
# Boot timing mark writes volatile monotonic log.
gf_boot_mark test-phase
grep -q ' test-phase$' "$GF_RUN_ROOT/ax53-boot-timing.log"
echo 'PASS: Build11 iproute2 trailing-space parsers, admin lock priority, and boot timing instrumentation'

# Build12 regressions: WAN DHCP ownership guard (managed/l2-only blocks, stock allows),
# recover-isolated allowed when preflight initially fails due to stock WAN lease,
# and lab-mode WAN LED refresh in stable:NORMAL and stable:FAILOVER (blocked in pending).
. "$LIB/native-l3-boot.sh"
printf 'mode=l2-only\n' > "$d/native-l3-boot.conf"
reject gf_native_l3_stock_allowed
[ "$(ax53_vendor_managed_state)" = active ]
# Restoring stock (managed disabled + native-l3 stock) re-enables stock DHCP path.
sed 's/^enabled=1/enabled=0/' "$GF_DATA_ROOT/managed-switch/config" > "$tmp/ms-off"
cp "$GF_DATA_ROOT/managed-switch/config" "$tmp/ms-on"
cp "$tmp/ms-off" "$GF_DATA_ROOT/managed-switch/config"
rm -f "$d/native-l3-boot.conf"
gf_native_l3_stock_allowed
[ "$(ax53_vendor_managed_state)" = inactive ]
cp "$tmp/ms-on" "$GF_DATA_ROOT/managed-switch/config"
printf 'mode=l2-only\n' > "$d/native-l3-boot.conf"
# Lab recover-isolated runs even when preflight fails before cleanup.
cat > "$GF_LIB_ROOT/board-adapter" <<'MOCK3'
#!/bin/sh
set -eu
d="$GF_DATA_ROOT/gateway-failover"
case "$1" in
    preflight|preflight-local) [ -f "$d/clean.marker" ];;
    recover-isolated) : > "$d/clean.marker";;
    verify-isolated) [ -f "$d/clean.marker" ];;
    *) exit 1;;
esac
MOCK3
chmod +x "$GF_LIB_ROOT/board-adapter"
rm -f "$d/clean.marker"
printf 'pending:takeover\n' > "$d/journal"
sh "$CLI" recover-isolated
[ -f "$d/clean.marker" ]
# Build13 regressions: dynamic WAN DHCP profile, GF2 context invariance across
# lease IP changes, non-overlap lease validation, and wan-dhcp.script bound/renew/deconfig.
cat > "$tmp/dhcp-platform.conf" <<'DHCPCONF'
wan_ip=dhcp
wan_prefix=dhcp
upstream_gateway=dhcp
primary_wan_observed=none
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
DHCPCONF
GF_CONTROL_IP=192.168.250.1
gf_l3_load "$tmp/dhcp-platform.conf"
[ "$GF_WAN_MODE" = dhcp ] && [ -z "$GF_WAN_IP" ] && [ -z "$GF_UPSTREAM" ]
ctx_before=$(gf_network_context)
# Direct lease fixtures use the same boot-local monotonic contract as events.
GF_CLOCK_FILE="$tmp/dhcp-clock"
printf '100.00 0.00\n' > "$GF_CLOCK_FILE"
lease_deadline=$(awk 'NR==1{printf "%.0f\n",$1+3600}' "$GF_CLOCK_FILE")
# Valid lease saves/loads and does NOT change GF2 network context.
gf_wan_lease_save 192.168.0.32 24 192.168.0.1 "1.1.1.1 8.8.8.8" "$lease_deadline"
gf_wan_lease_load
[ "$GF_WAN_IP" = 192.168.0.32 ] && [ "$GF_WAN_PREFIX" = 24 ] && [ "$GF_WAN_NET" = 192.168.0.0/24 ] && [ "$GF_UPSTREAM" = 192.168.0.1 ]
[ "$(gf_network_context)" = "$ctx_before" ]
# Lease IP change preserves GF2 network context and dnsmasq config has no static @WAN_IP bind.
gf_wan_lease_save 192.168.0.77 24 192.168.0.1 "1.1.1.1" "$lease_deadline"
gf_wan_lease_load
[ "$GF_WAN_IP" = 192.168.0.77 ]
[ "$(gf_network_context)" = "$ctx_before" ]
gf_dns_config | grep -qx 'server=1.1.1.1@eth1.4094'
# Malformed and old dynamic receipts must fail closed without leaving a prior
# successful lease in shell globals.
cat > "$GF_RUN/wan.applied" <<'BADLEASE'
wan_ip=192.168.0.77
wan_prefix=24
wan_net=192.168.0.0/24
upstream_gateway=192.168.0.1
dns=1.1.1.1
expires_at=3700
expires_at=3800
BADLEASE
if gf_wan_applied_load; then exit 1; fi
[ -z "$GF_WAN_IP" ] && [ -z "$GF_UPSTREAM" ] && [ -z "$GF_WAN_EXPIRES" ]
# A pre-expiry Build13 dynamic receipt has no monotonic deadline. It must not
# be adopted after upgrade/reboot; static mode remains backward-compatible.
cat > "$GF_RUN/wan.applied" <<'OLDLEASE'
wan_ip=192.168.0.77
wan_prefix=24
wan_net=192.168.0.0/24
upstream_gateway=192.168.0.1
dns=1.1.1.1
OLDLEASE
if gf_wan_applied_load; then exit 1; fi
[ -z "$GF_WAN_IP" ] && [ -z "$GF_UPSTREAM" ]
GF_WAN_MODE=static
gf_wan_applied_load
[ "$GF_WAN_IP" = 192.168.0.77 ]
GF_WAN_MODE=dhcp
# Reject overlapping/invalid dynamic WAN leases (LAN 172.24.0.0/13, control 192.168.250.0/30, loopback, gw==ip).
reject gf_wan_lease_validate 172.24.0.50 24 172.24.0.1
reject gf_wan_lease_validate 192.168.250.2 30 192.168.250.1
reject gf_wan_lease_validate 127.0.0.2 8 127.0.0.1
reject gf_wan_lease_validate 192.168.0.1 24 192.168.0.1
gf_wan_lease_clear
[ ! -e "$GF_RUN/wan.lease" ] && [ -z "$GF_WAN_IP" ]
sh -n "$LIB/wan-dhcp.script"
echo 'PASS: Build13 dynamic WAN DHCP profile, lease lifecycle, GF2 invariance, and overlap rejection'


# Build13: exercise the actual in-process dispatcher, not a mock that
# simply reports success for recover-isolated. Early exit in a single
# step must never skip recovery or its final physical verification.
(
    awk '/^dispatch_step\(\) \{/{inside=1} /^platform\(\) \{ dispatch_step/{inside=0} inside{print}' \
        "$LIB/qualified-platform" > "$tmp/dispatcher.sh"
    . "$tmp/dispatcher.sh"
    . "$LIB/transition.sh"
    platform() { dispatch_step "$@"; }
    control=99
    QUAL=true
    rtl_verify() { [ "$1" = "$(cat "$tmp/recovery-layout")" ]; }
    require_recovery() { return 0; }
    gf_l3_off() { return 0; }
    rtl_disable_local_wan() {
        printf '%s\n' disable-wan >> "$tmp/recovery-events"
        printf '%s\n' fenced > "$tmp/recovery-layout"
    }
    gf_l3_recover() { printf '%s\n' cleanup-l3 >> "$tmp/recovery-events"; }
    gf_probe_restore() { printf '%s\n' restore-probe >> "$tmp/recovery-events"; }
    for initial in fallback fenced; do
        printf '%s\n' "$initial" > "$tmp/recovery-layout"
        : > "$tmp/recovery-events"
        gf_recover_isolated
        # The sentinel after the dispatcher detects premature process exit.
        grep -qx cleanup-l3 "$tmp/recovery-events"
        grep -qx restore-probe "$tmp/recovery-events"
        [ "$(cat "$tmp/recovery-layout")" = fenced ]
        printf '%s\n' "$initial" >> "$tmp/recovery-completed"
    done
    rtl_disable_local_wan() { return 1; }
    printf '%s\n' fallback > "$tmp/recovery-layout"
    : > "$tmp/recovery-events"
    reject gf_recover_isolated
    [ ! -s "$tmp/recovery-events" ]
    printf '%s\n' failure-checked >> "$tmp/recovery-completed"
)
[ "$(cat "$tmp/recovery-completed")" = "$(printf 'fallback\nfenced\nfailure-checked')" ]

# Status must remain available while another process owns the network,
# without claiming fresh hardware qualification or changing its lock.
gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/ax53-lock-recovery.lock"
lock_before=$(cat "$GF_RUN_ROOT/ax53-network.lock/owner")
sh "$CLI" status > "$tmp/status-busy"
grep -qx snapshot=unverified "$tmp/status-busy"
grep -qx adapter=unverified "$tmp/status-busy"
grep -qx journal=pending:takeover "$tmp/status-busy"
sh "$CLI" runner-policy >/dev/null
sh "$CLI" wan-led-policy >/dev/null
[ "$(cat "$GF_RUN_ROOT/ax53-network.lock/owner")" = "$lock_before" ]
gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
echo 'PASS: in-process recovery completeness and nonblocking status'


# Stop-monitor cancellation is checked inside the recovery lock, not only
# in the supervisor before launching a potentially stale child.
rm -f "$GF_RUN_ROOT/gateway-failover.monitor-request"
rc=0
sh "$CLI" boot-fallback-l3 supervised || rc=$?
[ "$rc" -eq 75 ]
[ "$(cat "$d/journal")" = pending:takeover ]

# Combined rollback must hold the same lock for both adapter operations.
# A failed WAN trial must report compensation, not a successful NORMAL.
cat > "$GF_LIB_ROOT/board-adapter" <<'MOCK4'
#!/bin/sh
set -eu
d="$GF_DATA_ROOT/gateway-failover"
. "$GF_LIB_ROOT/process-lock.sh"
gf_lock_owned_by_ancestor "$GF_RUN_ROOT/ax53-network.lock" || exit 1
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ] || exit 1
case "$1" in
    preflight|preflight-local) exit 0;;
    verify-return) [ -f "$d/recovered-primary" ];;
    recover-isolated)
        cat "$GF_RUN_ROOT/ax53-network.lock/owner" > "$d/recovery-owner"
        : > "$d/recovered-isolation";;
    verify-isolated) [ -f "$d/recovered-isolation" ];;
    recover-primary)
        cmp -s "$d/recovery-owner" "$GF_RUN_ROOT/ax53-network.lock/owner"
        [ "$(cat "$d/journal")" = pending:return ]
        if [ -f "$d/fail-primary" ]; then
            : > "$d/recovered-fallback"
            exit 42
        fi
        : > "$d/recovered-primary";;
    verify-takeover) [ -f "$d/recovered-fallback" ];;
    *) exit 1;;
esac
MOCK4
chmod +x "$GF_LIB_ROOT/board-adapter"
printf 'lab-recover\n' > "$GF_RUN_ROOT/gateway-failover.monitor-request"
reject sh "$CLI" recover-normal
sh "$CLI" recover-normal --confirmed-local-lab
[ "$(cat "$d/journal")" = stable:NORMAL ]
[ -f "$d/recovered-primary" ]
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ]
rm -f "$d/recovered-primary" "$d/recovered-isolation"
printf 'pending:takeover\n' > "$d/journal"
: > "$d/fail-primary"
rc=0
sh "$CLI" recover-normal --confirmed-local-lab || rc=$?
[ "$rc" -eq 42 ]
[ "$(cat "$d/journal")" = stable:FAILOVER ]
echo 'PASS: cancellation under lock and single-lock primary rollback'
