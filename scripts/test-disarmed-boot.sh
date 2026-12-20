#!/bin/sh
# Host-only fixtures. Never call the live switch or write network interfaces.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
for name in process-lock.sh control-profile.sh managed-profile.sh transaction-profile.sh vid1-transition.sh control-autostart.sh disarmed-boot.sh vendor-guard.sh; do
    . "$LIB/$name"
done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
data="$tmp/gateway-failover"
run="$tmp/run"
managed="$tmp/managed-switch"
mkdir "$data" "$run" "$managed"
GF_DATA_ROOT="$tmp"; GF_RUN_ROOT="$run"; GF_LIB_ROOT="$LIB"
export GF_DATA_ROOT GF_RUN_ROOT GF_LIB_ROOT
previous=12345678-1234-1234-1234-123456789abc
fixture_current=87654321-4321-4321-4321-cba987654321
gf_boot_id_current(){ printf '%s\n' "$fixture_current"; }
reject(){ if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi; }
cat > "$data/config" <<'CONFIG'
mode=disabled
interval=1
fail_samples=3
recovery_samples=30
auto_return=0
CONFIG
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
cat > "$data/board.conf" <<'CONFIG'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
CONFIG
gf_control_load "$data/board.conf"
[ "$GF_BOARD_ABI" = ax53-v1-rtl8367s-1 ] && [ -z "$GF_FIRMWARE_HASH" ]
cp "$data/board.conf" "$tmp/abi"
sed 's/ax53-v1-rtl8367s-1/ax53-v1-rtl8367s-2/' "$tmp/abi" > "$tmp/bad"
reject gf_control_load "$tmp/bad"
sed '/^board_abi=/d' "$tmp/abi" > "$tmp/legacy"
printf 'firmware_sha256=%064d\n' 1 >> "$tmp/legacy"
gf_control_load "$tmp/legacy"
[ -z "$GF_BOARD_ABI" ] && [ "${#GF_FIRMWARE_HASH}" -eq 64 ]
cat "$tmp/abi" >> "$tmp/legacy"
reject gf_control_load "$tmp/legacy"
cp "$data/board.conf" "$data/control.profile"
digest=$(gf_vid1_profile_digest "$data")
printf '99 install primary %s %s\n' "$digest" "$previous" > "$data/vid1.owner"
gf_boot_disarmed_gate "$data" "$run"
[ "$boot_intent" = none ] && [ "$boot_owner_present" = yes ]
# Build17's 1-second interval and an owner from the previous kernel boot are
# a valid NORMAL recovery precondition, not an authorization failure.
printf 'stable:NORMAL\n' > "$data/journal"
gf_boot_disarmed_gate "$data" "$run"
[ "$boot_previous" = "$previous" ] && [ "$boot_previous" != "$fixture_current" ]
# Refuse armed/observe, wrong boot, corrupted or unrelated durable state.
for mode in auto lab; do
    sed "s/^mode=disabled/mode=$mode/" "$data/config" > "$tmp/config"
    cp "$data/config" "$tmp/disabled"
    cp "$tmp/config" "$data/config"
    reject gf_boot_disarmed_gate "$data" "$run"
    cp "$tmp/disabled" "$data/config"
done
sed 's/^mode=disabled/mode=observe/' "$data/config" > "$tmp/config"
cp "$data/config" "$tmp/disabled"
cp "$tmp/config" "$data/config"
gf_boot_disarmed_gate "$data" "$run"
cp "$tmp/disabled" "$data/config"
( fixture_current=$previous; reject gf_boot_disarmed_gate "$data" "$run" )
( gf_boot_id_current(){ return 1; }; reject gf_boot_disarmed_gate "$data" "$run" )
for file in "$data/vid1.pending" "$data/control.pending" "$run/gateway-failover.monitor-request"; do
    : > "$file"
    reject gf_boot_disarmed_gate "$data" "$run"
    rm "$file"
done
printf 'stable:FAILOVER\n' > "$data/journal"
reject gf_boot_disarmed_gate "$data" "$run"
rm "$data/journal"
printf 'apply\n' > "$managed/transition.pending"
reject gf_boot_disarmed_gate "$data" "$run"
rm "$managed/transition.pending"
printf 'bad\n' >> "$data/control.profile"
reject gf_boot_disarmed_gate "$data" "$run"
cp "$data/board.conf" "$data/control.profile"
cat > "$tmp/reset" <<'LAYOUT'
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
LAYOUT
gf_boot_layout 99 reset < "$tmp/reset"
reject gf_boot_layout 99 baseline < "$tmp/reset"
sed -e 's/vlan|2|0|0/vlan|2|65566|28/' -e 's/vlan|4094|0|0/vlan|4094|3|1/' \
    -e 's/port|0|1|0|0/port|0|4094|0|0/' -e 's/port|1|1|0|0/port|1|2|0|0/' \
    -e 's/port|2|1|0|0/port|2|2|0|0/' -e 's/port|3|1|0|0/port|3|2|0|0/' \
    -e 's/port|4|1|0|0/port|4|2|0|0/' -e 's/port|16|1|0|0/port|16|1|0|1/' "$tmp/reset" > "$tmp/baseline"
gf_boot_layout 99 baseline < "$tmp/baseline"
# Only exact prefixes of the canonical apply_profile writer sequence are
# recoverable under an already durable boot-reconcile intent.
sed -e 's/vlan|4094|0|0/vlan|4094|3|1/' \
    -e 's/port|0|1|0|0/port|0|4094|0|0/' \
    -e 's/port|1|1|0|0/port|1|2|0|0/' \
    -e 's/port|16|1|0|0/port|16|1|0|1/' "$tmp/reset" > "$tmp/apply-prefix-4"
gf_boot_layout_apply_prefix 99 4 < "$tmp/apply-prefix-4"
reject gf_boot_layout_apply_prefix 99 5 < "$tmp/apply-prefix-4"
sed 's/vlan|5|0|0/vlan|5|3|1/' "$tmp/apply-prefix-4" > "$tmp/unknown-prefix"
reject gf_boot_layout_apply_prefix 99 4 < "$tmp/unknown-prefix"
# Regressions: real five-field PVID/priority/type grammar. Four-field
# synthetic rows, nonzero priority and incorrect CPU type must fail closed.
sed -E 's/^(port\|[0-9]+\|[0-9]+)\|0\|([012])$/\1|\2/' "$tmp/baseline" > "$tmp/old-format"
reject gf_boot_layout 99 baseline < "$tmp/old-format"
sed 's/port|16|1|0|1/port|16|1|1|1/' "$tmp/baseline" > "$tmp/wrong-priority"
reject gf_boot_layout 99 baseline < "$tmp/wrong-priority"
sed 's/port|16|1|0|1/port|16|1|0|0/' "$tmp/baseline" > "$tmp/wrong-type"
reject gf_boot_layout 99 baseline < "$tmp/wrong-type"

reject gf_boot_layout 99 reset < "$tmp/baseline"
sed 's/vlan|99|0|0/vlan|99|3|1/' "$tmp/reset" > "$tmp/dirty"
reject gf_boot_layout 99 reset < "$tmp/dirty"
sed '$d' "$tmp/reset" > "$tmp/short"
reject gf_boot_layout 99 reset < "$tmp/short"
# Interrupted recovery: durable intent still fences stock after archive.
gf_boot_disarmed_gate "$data" "$run"
printf 'boot-reconcile:%s\n' "$previous" > "$managed/transition.pending"
gf_boot_disarmed_gate "$data" "$run"
[ "$boot_intent" = "$previous" ]
reject ax53_vendor_policy_allows
printf 'receipt\n' > "$data/commissioned.digest"
printf 'receipt\n' > "$data/lab-return.digest"
gf_boot_archive_disarmed "$data"
backup="$data/recovery-boot-$previous"
[ ! -e "$data/vid1.owner" ] && [ ! -e "$data/control.profile" ]
[ "$(cat "$data/commissioned.digest")" = receipt ] && [ "$(cat "$data/lab-return.digest")" = receipt ]
[ -f "$backup/vid1.owner" ] && [ -f "$backup/control.profile" ]
gf_boot_disarmed_gate "$data" "$run"
[ "$boot_owner_present" = no ]
reject ax53_vendor_policy_allows
printf 'bad\n' >> "$backup/managed.conf"
reject gf_boot_disarmed_gate "$data" "$run"
cp "$managed/config" "$backup/managed.conf"
gf_boot_disarmed_gate "$data" "$run"
rm "$managed/transition.pending"
reject gf_boot_disarmed_gate "$data" "$run"
ax53_vendor_policy_allows
# Lock creation is idempotent and never truncates a native inode.
lock="$run/switch-set.lock"
rm -f "$lock"
gf_native_switch_lock_init "$lock"
[ -f "$lock" ] && [ ! -L "$lock" ]
printf 'preserve\n' > "$lock"
gf_native_switch_lock_init "$lock"
[ "$(cat "$lock")" = preserve ]
# Repeated initialization cannot replace a file currently held by a writer.
exec 9<>"$lock"
flock -n -x 9
inode_before=$(ls -i "$lock" | awk '{print $1}')
gf_native_switch_lock_init "$lock"
inode_after=$(ls -i "$lock" | awk '{print $1}')
[ "$inode_before" = "$inode_after" ]
if (exec 8<>"$lock"; flock -n -x 8); then
    echo "native lock initializer displaced a live writer" >&2
    exit 1
fi
flock -u 9
exec 9>&-
ln -s "$lock" "$run/link"
reject gf_native_switch_lock_init "$run/link"
mkdir "$run/directory"
reject gf_native_switch_lock_init "$run/directory"
# An automatic installation cut by power loss before owner publication
# can be archived after a new boot; a manual pending operation cannot.
cp "$data/board.conf" "$tmp/board"
rm -rf "$backup"
# The control intent is distinct from the ASIC owner: only topology and
# policy changes invalidate automatic L2 setup; credentials are independent.
printf 'synthetic platform profile\n' > "$data/platform.conf"
printf 'mode=l2-only\n' > "$data/native-l3-boot.conf"
printf 'mode=software-only\n' > "$data/offload-boot.conf"
printf 'managed\n' > "$data/control-autostart.conf"
printf '%064d\n' 123 > "$data/control.key"
chmod 600 "$data/control.key"
auto_digest=$(gf_control_boot_digest "$data")
[ "$auto_digest" != "$digest" ]
gf_control_boot_intent_write "$data/control-boot.intent" "$auto_digest" "$previous"
legacy_digest=$(gf_control_boot_digest "$data" legacy)
gf_control_boot_intent_matches "$data" "$legacy_digest $previous" "$previous"
mv "$data/control.key" "$tmp/key-saved"
[ "$(gf_control_boot_digest "$data")" = "$auto_digest" ]
gf_control_boot_intent_matches "$data" "$auto_digest $previous" "$previous"
gf_boot_disarmed_gate "$data" "$run"
reject gf_control_boot_intent_matches "$data" "$legacy_digest $previous" "$previous"
mv "$tmp/key-saved" "$data/control.key"
# Changing platform.conf or wan-led.conf MUST NOT invalidate disarmed L2/control boot recovery!
cp "$data/platform.conf" "$tmp/platform"
printf 'changed\n' >> "$data/platform.conf"
[ "$(gf_control_boot_digest "$data")" = "$auto_digest" ]
cp "$tmp/platform" "$data/platform.conf"
printf 'enabled\n' > "$data/wan-led.conf"
[ "$(gf_control_boot_digest "$data")" = "$auto_digest" ]
rm "$data/wan-led.conf"
# Changing control-autostart.conf or board.conf DOES invalidate control-boot.intent.
printf 'manual\n' > "$data/control-autostart.conf"
reject gf_boot_disarmed_gate "$data" "$run"
printf 'managed\n' > "$data/control-autostart.conf"
[ "$(gf_control_boot_digest "$data")" = "$auto_digest" ]
gf_vid1_intent_record "$data/vid1.pending" 99 install stock "$digest" "$previous"
gf_vid1_intent_record "$data/vid1.pending" 99 install vid1-cleared "$digest" "$previous"
gf_boot_disarmed_gate "$data" "$run"
[ "$boot_auto_interrupted" = yes ] && [ "$boot_owner_present" = no ]
reject ax53_vendor_policy_allows
printf 'boot-reconcile:%s\n' "$previous" > "$managed/transition.pending"
gf_boot_archive_disarmed "$data"
[ ! -e "$data/control-boot.intent" ] && [ ! -e "$data/vid1.pending" ]
[ -f "$backup/control-boot.intent" ] && [ -f "$backup/vid1.pending" ]
gf_boot_disarmed_gate "$data" "$run"
cp "$data/board.conf" "$tmp/board-saved"
printf 'changed after archive\n' >> "$data/board.conf"
reject gf_boot_disarmed_gate "$data" "$run"
cp "$tmp/board-saved" "$data/board.conf"
gf_boot_disarmed_gate "$data" "$run"
rm "$managed/transition.pending"
reject gf_boot_disarmed_gate "$data" "$run"
# A typed canonical apply record can be recovered only after reboot,
# with the original switch profile and no other transition or ownership.
gf_boot_id_current(){ printf '%s\n' "$fixture_current"; }
( fixture_current=$previous; gf_boot_apply_record "$managed" ) > "$managed/transition.pending"
gf_boot_apply_gate "$managed" "$data" "$run"
reject ax53_vendor_policy_allows
( fixture_current=$previous; reject gf_boot_apply_gate "$managed" "$data" "$run" )
cp "$managed/config" "$tmp/managed-original"
printf '# changed bytes\n' >> "$managed/config"
reject gf_boot_apply_gate "$managed" "$data" "$run"
cp "$tmp/managed-original" "$managed/config"
printf 'stable:FAILOVER\n' > "$data/journal"
reject gf_boot_apply_gate "$managed" "$data" "$run"
rm "$data/journal"
printf 'apply\n' > "$managed/transition.pending"
reject gf_boot_apply_gate "$managed" "$data" "$run"
echo 'PASS: disarmed boot recovery, automatic interrupted enrollment, typed boot apply, board ABI, ownership, archive and native lock'

rm "$managed/transition.pending"
cp "$data/board.conf" "$data/control.profile"
printf '99 install primary %s %s\n' "$digest" "$previous" > "$data/vid1.owner"
sed 's/^mode=disabled/mode=auto/' "$data/config" > "$tmp/armed"
cp "$tmp/armed" "$data/config"
printf 'stable:FAILOVER\n' > "$data/journal"
reject gf_normal_boot_policy_stage "$data"
[ ! -e "$data/boot-desired.conf" ]
printf 'stable:NORMAL\n' > "$data/journal"
( fixture_current=$previous; reject gf_normal_boot_policy_stage "$data" )
gf_normal_boot_policy_stage "$data"
cmp -s "$tmp/armed" "$data/boot-desired.conf"
grep -qx mode=observe "$data/config"
gf_normal_boot_policy_matches "$data"
gf_boot_disarmed_gate "$data" "$run"
echo 'PASS: NORMAL armed boot preserves desired policy and stages L2 without automatically granting authority'

# Bounded retention of recovery-boot* directories: keeps newest N, preserves
# protected/active backups, symlinks, non-canonical names, and unknown evidence.
prune_dir="$tmp/prune-test"
mkdir -p "$prune_dir/gateway-failover" "$prune_dir/managed-switch"
p_data="$prune_dir/gateway-failover"
u1=11111111-1111-1111-1111-111111111111
u2=22222222-2222-2222-2222-222222222222
u3=33333333-3333-3333-3333-333333333333
u4=44444444-4444-4444-4444-444444444444
u5=55555555-5555-5555-5555-555555555555
u6=66666666-6666-6666-6666-666666666666
for pair in "$u1:202601010001" "$u2:202601010002" "$u3:202601010003" "$u4:202601010004" "$u5:202601010005" "$u6:202601010006"; do
    u=${pair%%:*}; ts=${pair#*:}
    mkdir -p "$p_data/recovery-boot-$u"
    printf 'board\n' > "$p_data/recovery-boot-$u/board.conf"
    touch -t "$ts" "$p_data/recovery-boot-$u"
done
# Put unknown file in u3 so it must be skipped even though it is older.
printf 'unknown\n' > "$p_data/recovery-boot-$u3/extra.bin"
touch -t 202601010003 "$p_data/recovery-boot-$u3"
mkdir -p "$p_data/recovery-boot-custom"
ln -s "$p_data/recovery-boot-$u6" "$p_data/recovery-boot-77777777-7777-7777-7777-777777777777"
# Keep=2, protected=u1 -> u6, u5 kept (newest 2), u1 kept (protected), u3 kept (unknown file),
# custom & symlink kept (non-canonical / symlink), u2 and u4 pruned!
gf_boot_prune_backups "$p_data" 2 "$u1"
[ -d "$p_data/recovery-boot-$u6" ] && [ -d "$p_data/recovery-boot-$u5" ]
[ -d "$p_data/recovery-boot-$u1" ] && [ -d "$p_data/recovery-boot-$u3" ]
[ ! -e "$p_data/recovery-boot-$u4" ] && [ ! -e "$p_data/recovery-boot-$u2" ]
[ -d "$p_data/recovery-boot-custom" ] && [ -L "$p_data/recovery-boot-77777777-7777-7777-7777-777777777777" ]
echo 'PASS: recovery-boot backup retention prunes only old canonical clean backups'

# Cold-boot RTL8367S reset state classification in rtl-snapshot.awk.
cat > "$tmp/reset.snap" <<'SNAP'
vid	members_hex	untag_hex
1	3001f	3001f
2	0	0
3	0	0
4	0	0
5	0	0
99	0	0
4094	0	0
port	0	1	0	0
port	1	1	0	0
port	2	1	0	0
port	3	1	0	0
port	4	1	0	0
port	16	1	0	0
port	17	1	0	0
ingress	223
accept	0
SNAP
[ "$(awk -v scope=operational -v classify=1 -v control=99 -f "$ROOT/scripts/rtl-snapshot.awk" "$tmp/reset.snap")" = reset ]
echo 'PASS: rtl-snapshot.awk classifies cold-boot reset state cleanly'
