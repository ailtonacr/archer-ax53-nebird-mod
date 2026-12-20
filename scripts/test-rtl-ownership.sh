#!/bin/bash
# Exercise live admission checks with a private tree and synthetic collector.
# This validates process/lease/profile fencing only; it cannot qualify hardware.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
SOURCE="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
lib="$tmp/lib"
data="$tmp/data"
run="$tmp/run"
mkdir -p "$lib" "$data/gateway-failover" "$data/managed-switch" "$run"
for file in process-lock.sh vendor-guard.sh control-profile.sh managed-profile.sh transaction-profile.sh vid1-transition.sh; do
    cp "$SOURCE/$file" "$lib/$file"
done
if sh -c 'set -o pipefail' 2>/dev/null; then
    cp "$SOURCE/rtl-ownership" "$lib/rtl-ownership"
else
    # Debian dash in the offline Docker toolchain lacks pipefail, which target
    # BusyBox ash supports; run the private test copy under bash instead.
    sed '1s|^#!/bin/sh$|#!/bin/bash|' "$SOURCE/rtl-ownership" > "$lib/rtl-ownership"
fi
cp "$ROOT/scripts/rtl-snapshot.awk" "$lib/rtl-snapshot.awk"
chmod 0755 "$lib/rtl-ownership"
: > "$lib/rtl-vlan-batch.awk"
cat > "$lib/rtl-full-diagnostic" <<'COLLECTOR'
#!/bin/sh
[ "$#" -ge 1 ] || exit 2
case "$1" in
    --scoped-observation)
        [ "$#" -eq 7 ] &&
            [ "$3" = --operational-layout ] &&
            [ "$6" = 7 ] && [ "$7" = 99 ] || exit 2
        case "${RTL_TEST_ACTION:-ok}" in
            fail) printf 'partial-output\n'; exit 1;;
            mutate) printf 'partial-output\n'; printf 'changed\n' >> "$GF_DATA_ROOT/gateway-failover/platform.conf";;
            mode-drift)
                sed 's/^mode=lab$/mode=auto/' "$GF_DATA_ROOT/gateway-failover/config" > "$GF_LIB_ROOT/new-config"
                mv "$GF_LIB_ROOT/new-config" "$GF_DATA_ROOT/gateway-failover/config";;
            journal-drift) printf 'stable:FAILOVER\n' > "$GF_DATA_ROOT/gateway-failover/journal";;
            freeze-drift) cp "$GF_RUN_ROOT/ax53-network.lock/owner" "$GF_RUN_ROOT/gateway-failover.arm.pending";;
            ok) :;;
            *) exit 2;;
        esac
        printf 'raw-scoped-capture\n';;
    --confirmed-local-lab)
        [ "$#" -eq 6 ] && [ "$3" = --full-layout ] && [ "$6" = 300 ] || exit 2
        case "${RTL_TEST_ACTION:-ok}" in
            transient-busy)
                n=$(cat "$GF_RUN_ROOT/full-attempts" 2>/dev/null || echo 0)
                n=$((n+1)); printf '%s\n' "$n" > "$GF_RUN_ROOT/full-attempts"
                if [ "$n" -lt 3 ]; then echo 'native switch lock busy' >&2; exit 75; fi;;
            always-busy) echo 'native switch lock busy' >&2; exit 75;;
            journal-drift) printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal";;
            boot-drift) printf '00000000-0000-0000-0000-000000000002\n' > "$GF_DATA_ROOT/gateway-failover/transaction.boot";;
            ok) :;;
            *) exit 2;;
        esac
        cat "$GF_LIB_ROOT/full-capture";;
    *) exit 2;;
esac
COLLECTOR
chmod 0755 "$lib/rtl-full-diagnostic"
cat > "$data/gateway-failover/board.conf" <<'BOARD'
control_vid=99
control_ip=172.20.0.1
peer_ip=172.20.0.2
firmware_sha256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BOARD
cat > "$data/managed-switch/config" <<'MANAGED'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
MANAGED
cat > "$data/gateway-failover/platform.conf" <<'PROFILE'
fixture-profile
PROFILE
cat > "$data/gateway-failover/config" <<'POLICY'
mode=lab
interval=5
fail_samples=6
recovery_samples=24
auto_return=0
POLICY
printf 'stable:NORMAL\n' > "$data/gateway-failover/journal"
: > "$run/switch-set.lock"
export GF_LIB_ROOT="$lib" GF_DATA_ROOT="$data" GF_RUN_ROOT="$run"
. "$lib/process-lock.sh"
. "$lib/transaction-profile.sh"
. "$lib/vid1-transition.sh"
gf_lock_acquire "$run/ax53-network.lock" "$run/maintenance"
trap 'gf_lock_release "$run/ax53-network.lock" 2>/dev/null || :; rm -rf "$tmp"' EXIT HUP INT TERM
invoke() {
    "$lib/rtl-ownership" with-readback 99 "$lib/rtl-full-diagnostic" \
        --scoped-observation "$lib/rtl-vlan-batch.awk" --operational-layout \
        /usr/lib/managed-switch/rtl-log.awk "$lib/rtl-snapshot.awk" 7 99
}
if "$lib/rtl-ownership" assert-transition 99 > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ "$(invoke)" = raw-scoped-capture ]

# No operational owner or disarmed mode means no acquisition.
sed 's/^mode=lab$/mode=disabled/' "$data/gateway-failover/config" > "$tmp/config"
cp "$tmp/config" "$data/gateway-failover/config"
if invoke > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
if "$lib/rtl-ownership" assert-transition 99 > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
rm -f "$run/gateway-failover.arm.pending"
sed 's/^mode=disabled$/mode=lab/' "$data/gateway-failover/config" > "$tmp/config"
cp "$tmp/config" "$data/gateway-failover/config"

# Any extant writer lease is a live blocker, not a stale marker.
lease_root="$run/gateway-failover.vendor"
mkdir -p "$lease_root"
identity=$(gf_identity "$$")
set -- $identity
mkdir "$lease_root/$1.$2"
if invoke > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
if "$lib/rtl-ownership" assert-transition 99 > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
rmdir "$lease_root/$1.$2"
rmdir "$lease_root"

# A disarmed maintenance setter requires the exact live freeze and a
# profile/boot-bound pending intent; those records are inputs, not proof alone.
owner=$(cat "$run/ax53-network.lock/owner")
printf '%s\n' "$owner" > "$run/gateway-failover.arm.pending"
vid1_digest=$(gf_vid1_profile_digest "$data/gateway-failover")
boot=$(gf_boot_id_current)
gf_vid1_intent_record "$data/gateway-failover/vid1.pending" 99 install stock "$vid1_digest" "$boot"
"$lib/rtl-ownership" assert-transition 99
rm "$run/gateway-failover.arm.pending" "$data/gateway-failover/vid1.pending"

# Failed acquisition or post-read profile drift must not leak partial output.
if RTL_TEST_ACTION=fail invoke > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
if RTL_TEST_ACTION=mutate invoke > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]

# Individually admissible states must not be interchangeable mid-read.
for action in mode-drift journal-drift freeze-drift; do
    if RTL_TEST_ACTION="$action" invoke > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
    [ ! -s "$tmp/out" ]
    cat > "$data/gateway-failover/config" <<'POLICY'
mode=lab
interval=5
fail_samples=6
recovery_samples=24
auto_return=0
POLICY
    printf 'stable:NORMAL\n' > "$data/gateway-failover/journal"
    rm -f "$run/gateway-failover.arm.pending"
done

# Full-table reset audit is a separate explicit path. The private collector
# supplies a synthetic stock table; this tests exact classification/context,
# not hardware access or physical ownership.
printf 'fixture-profile\n' > "$data/gateway-failover/platform.conf"
source_profile="$data/gateway-failover"
cp "$source_profile/platform.conf" "$source_profile/transaction.profile"
cp "$source_profile/board.conf" "$source_profile/transaction.board"
cp "$data/managed-switch/config" "$source_profile/transaction.managed"
old_boot=00000000-0000-0000-0000-000000000001
gf_txn_digest "$source_profile" > "$tmp/digest"
digest=$(cat "$tmp/digest")
printf '%s\n' "$digest" > "$source_profile/transaction.seal"
printf '%s\n' "$old_boot" > "$source_profile/transaction.boot"
vid1_digest=$(gf_vid1_profile_digest "$source_profile")
printf '99 install primary %s %s\n' "$vid1_digest" "$old_boot" > "$source_profile/vid1.owner"
printf 'stable:FAILOVER\n' > "$source_profile/journal"
{
    printf 'vid\tmembers_hex\tuntag_hex\n'
    vid=1
    while [ "$vid" -le 4094 ]; do
        case "$vid" in
            1) printf '1\t3001f\t3001f\n';;
            2) printf '2\t1001e\t1c\n';;
            4094) printf '4094\t3\t1\n';;
            *) printf '%s\t0\t0\n' "$vid";;
        esac
        vid=$((vid+1))
    done
    for port in 0 1 2 3 4 16 17; do
        pvid=2; ptype=0
        [ "$port" = 0 ] && pvid=4094
        [ "$port" = 16 ] && { pvid=1; ptype=1; }
        [ "$port" = 17 ] && pvid=1
        printf 'port\t%s\t%s\t0\t%s\n' "$port" "$pvid" "$ptype"
    done
    printf 'ingress\t223\naccept\t4096\n'
} > "$lib/full-capture"
awk -v classify=1 -v control=99 -f "$lib/rtl-snapshot.awk" "$lib/full-capture" > "$tmp/direct-state"
[ "$(cat "$tmp/direct-state")" = stock ]
audit_state=$("$lib/rtl-ownership" audit-reset-state 99 2>"$tmp/audit.err") || {
    cat "$tmp/audit.err" >&2
    exit 1
}
[ "$audit_state" = stock ]
rm -f "$run/full-attempts"
audit_state=$(RTL_TEST_ACTION=transient-busy "$lib/rtl-ownership" audit-reset-state 99) ||
    { echo "reset audit did not recover from bounded lock contention" >&2; exit 1; }
[ "$audit_state" = stock ] && [ "$(cat "$run/full-attempts")" = 3 ]
rc=0
RTL_TEST_ACTION=always-busy "$lib/rtl-ownership" audit-reset-state 99 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$tmp/out" ] &&
    grep -q 'failed after 3 attempts.*native switch lock busy' "$tmp/err" ||
    { echo "reset audit did not report bounded exhaustion without exposing output" >&2; exit 1; }
for action in journal-drift boot-drift; do
    if RTL_TEST_ACTION="$action" "$lib/rtl-ownership" audit-reset-state 99 > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
    [ ! -s "$tmp/out" ]
    printf 'stable:FAILOVER\n' > "$source_profile/journal"
    printf '%s\n' "$old_boot" > "$source_profile/transaction.boot"
done
sed 's/^100\t0\t0$/100\t1\t1/' "$lib/full-capture" > "$tmp/bad-capture"
cp "$tmp/bad-capture" "$lib/full-capture"
if "$lib/rtl-ownership" audit-reset-state 99 > "$tmp/out" 2>"$tmp/err"; then exit 1; fi
[ ! -s "$tmp/out" ]
echo 'OK: rtl-ownership live context, writer lease, buffered scoped read, profile/policy/journal/freeze drift, prior boot drift and exact full-table reset classification (synthetic collector only)'
