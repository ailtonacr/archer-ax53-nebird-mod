#!/usr/bin/env bash
# Upgrade the local Archer AX53 using TP-Link's native validated upgrade path.
# Default is read-only; --apply requires an attended local recovery window.
set -euo pipefail
umask 077

die() { printf 'ABORT: %s\n' "$*" >&2; exit 1; }
usage() {
    echo "Usage: $0 BUILD_DIR EXPECTED_SHA256 [--apply [--operator-confirmed-recovery]]"
    echo "Default: read-only preflight. --apply: backup, upload, native check, attended flash."
    exit 2
}
[[ $# -ge 2 && $# -le 4 ]] || usage
[[ $# == 2 || $3 == --apply ]] || usage
[[ $# -lt 4 || $4 == --operator-confirmed-recovery ]] || usage
apply=$(( $# >= 3 ))
operator_confirmed=$(( $# == 4 ))
dir=$(realpath -e "$1")
digest=$2
[[ $digest =~ ^[a-f0-9]{64}$ ]] || die "expected SHA256 required"
image="$dir/output/Archer-AX53-Failover-final.bin"
meta="$dir/source/rootfs/etc/managed-switch-build"
[[ -f $image && -f $meta ]] || die "missing firmware or build metadata"
[[ $(cat "$dir/output/build.exit") == 0 ]] || die "build failed"
[[ $(sha256sum "$image" | cut -d' ' -f1) == "$digest" ]] || die "firmware SHA256 mismatch"
field() { awk -F= -v k="$2" '$1==k {n++;v=substr($0,length(k)+2)} END{if(n!=1||v=="")exit 1;print v}' "$1"; }
target_build=$(field "$meta" build)
target_commit=$(field "$meta" git_commit)
target_stock=$(field "$meta" stock_sha256)
[[ $target_build =~ ^[1-9][0-9]{0,5}$ && $target_commit =~ ^[a-f0-9]{40}$ ]] || die "invalid target metadata"
[[ $(field "$meta" git_branch) == feat/managed-switch-router-on-a-stick ]] || die "unexpected branch"
# Build18 uses the structured independent verification receipt. The
# legacy marker remains supported only for historical candidate images.
repo=$(cd "$(dirname "$0")/.." && pwd)
if (( target_build >= 18 )); then
    python3 "$repo/scripts/verify-release-evidence.py" "$dir" "$digest" ||
        die "candidate evidence does not bind the frozen image"
else
    # Historical images retain their original checklist contract, but
    # execute the trusted repository checker, not code in the build tree.
    python3 "$repo/scripts/check-build-gate.py" "$dir/source/CHECKLIST.md" --phase build ||
        die "candidate build gate is blocked"
    [[ $(cat "$dir/output/verify.exit") == 0 ]] || die "independent verification failed"
fi

ax() {
    ssh -i "$HOME/.ssh/ax53_recovery" -o IdentitiesOnly=yes -o BatchMode=yes \
        -o StrictHostKeyChecking=yes -o ConnectTimeout=5 -p 2222 root@172.24.0.2 "$@"
}
current=$(ax 'cat /etc/managed-switch-build')
live_field() { printf '%s\n' "$current" | awk -F= -v k="$1" '$1==k {n++;v=substr($0,length(k)+2)} END{if(n!=1||v=="")exit 1;print v}'; }
old_build=$(live_field build)
[[ $old_build =~ ^[1-9][0-9]{0,5}$ ]] || die "invalid running build"
(( target_build > old_build )) || die "target is not a newer build"
[[ $(live_field stock_sha256) == "$target_stock" ]] || die "different stock base"
[[ $(ax 'grep "^product_name:" /etc/partition_config/product-info') == 'product_name:Archer AX53' ]] || die "wrong model"
[[ $(ax 'grep "^hw_ver:" /etc/partition_config/product-info') == 'hw_ver:00000001' ]] || die "wrong hardware revision"
# Exact known rollback images for this device. A newly observed running
# revision requires a separately reviewed recovery artifact; never guess.
case "$old_build:$(live_field git_commit)" in
    16:2d0a9fd55d79fcf0059ed50276ec3c4fe225ef63)
        rollback_dir="$HOME/projects/router_turbo/ax53-final-build16-2d0a9fd"
        rollback_sha=038fa4663b2474e5cf7f975fe5844205b9287f1c01449767d083a079865cfcaa;;
    17:7878eb6f87072ecbe38adee069e0757d7520ff1a)
        rollback_dir="$HOME/projects/router_turbo/ax53-final-build17-7878eb6"
        rollback_sha=a86bdf80704652d7b6f79ca7f14a94d475e1e0ee1097b19b89801ffac2bb29c7;;
    *) die "rollback must be reviewed for current build";;
esac
rollback="$rollback_dir/output/Archer-AX53-Failover-final.bin"
[[ -f $rollback && $(sha256sum "$rollback" | cut -d' ' -f1) == "$rollback_sha" ]] ||
    die "verified rollback image absent"
[[ $(cat "$rollback_dir/output/build.exit") == 0 &&
   $(cat "$rollback_dir/output/verify.exit") == 0 ]] ||
    die "rollback build or independent verification evidence missing"
status=$(ax 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/sbin/ax53-failover status --verify')
for required in phase=NORMAL journal=stable:NORMAL running=no dhcp_state=off adapter=qualified; do
    grep -Fxq "$required" <<< "$status" || die "unsafe router state: expected $required"
done
locks=$(ax 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/sbin/ax53-failover lock-status')
for lock in network runner maintenance freeze; do
    grep -Fxq "$lock=absent" <<< "$locks" || die "active $lock lock"
done
size=$(stat -c %s "$image")
need_kb=$(( (size+1023)/1024 + 24576 ))
free_kb=$(ax 'df -k /tmp | awk "END{print \$4}"')
mem_kb=$(ax 'awk "/^MemAvailable:/{print \$2}" /proc/meminfo')
[[ $free_kb =~ ^[0-9]+$ && $mem_kb =~ ^[0-9]+$ ]] || die "unable to check RAM"
(( free_kb >= need_kb && mem_kb >= need_kb )) || die "insufficient tmpfs/RAM headroom"
ax 'test -x /sbin/sysupgrade && test -x /usr/bin/nvrammanager && test ! -e /tmp/firmware.bin && test ! -e /tmp/firmware_up_lock && test ! -e /tmp/firmware_lock.lua' || die "native upgrade path unavailable or busy"
printf 'Preflight OK: Build %s -> %s (%s), SHA256 %s\n' "$old_build" "$target_build" "$target_commit" "$digest"
if (( ! apply )); then
    echo "Read-only preflight complete. No flash performed."
    exit 0
fi
# A frozen pre-build checklist cannot itself contain later install evidence.
# Require the reviewed engineering tracker as well as exact artifact checks.
repo=$(cd "$(dirname "$0")/.." && pwd)
python3 "$repo/scripts/check-build-gate.py" "$repo/CHECKLIST.md" --phase install || die "installation gate is blocked"
if (( operator_confirmed )); then
    echo "Explicit operator approval and recovery attestation supplied; target remains hash-bound."
else
    [[ -t 0 ]] || die "attended local terminal required"
    read -r -p "Confirm local recovery access and stable power by typing PREPARE: " answer
    [[ $answer == PREPARE ]] || die "cancelled"
fi
backup=$(mktemp -d "$dir/upgrade-backup.XXXXXX")
printf '%s\n' "$current" > "$backup/previous-build.txt"
printf '%s\n' "$status" > "$backup/previous-status.txt"
# Private configuration backup only; never print its contents or commit it.
ax 'tar -C / -czf - etc/config tp_data/managed-switch tp_data/gateway-failover' > "$backup/config-before.tar.gz"
tar -tzf "$backup/config-before.tar.gz" >/dev/null
echo "Private backup: $backup"
remote=$(ax 'umask 077; mktemp -d /tmp/ax53-upgrade.XXXXXX')
[[ $remote =~ ^/tmp/ax53-upgrade\.[A-Za-z0-9]+$ ]] || die "invalid staging path"
ax "cat > '$remote/firmware.bin'" < "$image"
ax "test \"\$(sha256sum '$remote/firmware.bin' | cut -d' ' -f1)\" = '$digest'" || die "upload hash mismatch"
ax "export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/bin/nvrammanager -c '$remote/firmware.bin'" || die "native image check failed"
echo "Native image validation passed. The next step interrupts network access."
if (( ! operator_confirmed )); then
    read -r -p "Type FLASH-BUILD-$target_build to begin (anything else cancels): " answer
    [[ $answer == "FLASH-BUILD-$target_build" ]] || die "cancelled; staged image retained"
fi
# Recheck state immediately before invoking stock sysupgrade. Never force
# image checks, write raw MTD, or retry an ambiguous/disconnected upgrade.
status=$(ax 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/sbin/ax53-failover status --verify')
for required in phase=NORMAL journal=stable:NORMAL running=no dhcp_state=off adapter=qualified; do
    grep -Fxq "$required" <<< "$status" || die "state changed: $required"
done
locks=$(ax 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/sbin/ax53-failover lock-status')
for lock in network runner maintenance freeze; do
    grep -Fxq "$lock=absent" <<< "$locks" || die "active $lock lock"
done
ax "test \"\$(sha256sum '$remote/firmware.bin' | cut -d' ' -f1)\" = '$digest'" || die "staged image changed"
echo "Invoking native sysupgrade once. An SSH disconnect is not evidence of success."
rc=0
ax "export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /sbin/sysupgrade '$remote/firmware.bin'" || rc=$?
echo "Native SSH exit=$rc. Do not restart or repeat the upgrade automatically."
# Allow stock reboot to complete, then require exact new build identity.
for ((i=0;i<60;i++)); do
    sleep 5
    if observed=$(ax 'cat /etc/managed-switch-build' 2>/dev/null); then
        if grep -Fxq "build=$target_build" <<< "$observed" &&
           grep -Fxq "git_commit=$target_commit" <<< "$observed"; then
            echo "New build identity verified."
            ax 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; /usr/sbin/ax53-failover status --verify'
            echo "Do not arm auto until the new manual lab cycle and commissioning pass."
            exit 0
        fi
    fi
done
die "new build identity not verified; use local recovery procedure, never retry blindly"
