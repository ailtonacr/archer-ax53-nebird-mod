#!/bin/bash
# Private temporary files; no hardware or network mutation.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
. "$LIB/process-lock.sh"
. "$LIB/transaction-profile.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
d="$tmp/gateway-failover"
mkdir "$d" "$tmp/managed-switch"
printf 'wan_ip=192.168.0.250\n' > "$d/platform.conf"
printf 'control_vid=99\n' > "$d/board.conf"
printf 'enabled=1\n' > "$tmp/managed-switch/config"
gf_boot_id_current() { echo 12345678-1234-1234-1234-123456789abc; }
# sync calls are real in production; a fault-injection fixture below replaces
# only the private file rename, never writes anywhere outside this temp tree.
sync() { :; }
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
gf_journal_write "$d/journal" stable:NORMAL
reject gf_transaction_snapshot "$d"
gf_journal_write "$d/journal" pending:takeover
gf_transaction_snapshot "$d"
gf_transaction_matches "$d"
for f in profile board managed boot seal; do
    [ "$(stat -c %a "$d/transaction.$f")" = 600 ]
done
gf_transaction_step_record "$d" snapshot-profile
grep -qx 'pending:takeover snapshot-profile' "$d/transaction.step"
reject gf_transaction_step_record "$d" 'bad step'
seal=$(cat "$d/transaction.seal")
printf 'wan_ip=192.168.0.251\n' > "$d/platform.conf"
reject gf_transaction_matches "$d"
gf_transaction_snapshot "$d"
gf_transaction_matches "$d"
[ "$(cat "$d/transaction.seal")" != "$seal" ]
# Tampering with one snapshot must never pass or be silently overwritten.
cp "$d/transaction.board" "$tmp/saved-board"
printf 'changed\n' > "$d/transaction.board"
reject gf_transaction_matches "$d"
reject gf_transaction_snapshot "$d"
cmp -s "$d/transaction.board" <(printf 'changed\n')
mv "$tmp/saved-board" "$d/transaction.board"
gf_transaction_matches "$d"
for f in profile board managed boot seal; do
    mv "$d/transaction.$f" "$tmp/original"
    ln -s "$tmp/original" "$d/transaction.$f"
    reject gf_transaction_matches "$d"
    reject gf_transaction_snapshot "$d"
    rm "$d/transaction.$f"
    mv "$tmp/original" "$d/transaction.$f"
done
# An interrupted publication leaves no seal, even if some old files match.
(
    mv() {
        case "$2" in */transaction.board) return 1;; esac
        command mv "$@"
    }
    reject gf_transaction_snapshot "$d"
)
[ ! -e "$d/transaction.seal" ]
reject gf_transaction_matches "$d"
gf_transaction_snapshot "$d"
gf_transaction_matches "$d"
# Existing boot replacement after a qualified reboot is permitted, while
# invalid boot metadata is not accepted.
printf '87654321-4321-4321-4321-cba987654321\n' > "$d/transaction.boot"
gf_transaction_matches "$d"
printf 'invalid\n' > "$d/transaction.boot"
reject gf_transaction_matches "$d"
# Power-loss leftovers from an interrupted publish/step are swept; any
# non-canonical object is preserved and refuses the operation.
printf '87654321-4321-4321-4321-cba987654321\n' > "$d/transaction.boot"
gf_transaction_snapshot "$d"
mkdir "$d/transaction.tmp.ORPHAN1"
printf x > "$d/transaction.tmp.ORPHAN1/transaction.profile"
printf x > "$d/transaction.step.tmp.ORPHAN2"
gf_transaction_snapshot "$d"
[ ! -e "$d/transaction.tmp.ORPHAN1" ] && [ ! -e "$d/transaction.step.tmp.ORPHAN2" ]
gf_transaction_matches "$d"
mkdir "$d/transaction.tmp.BAD"
printf x > "$d/transaction.tmp.BAD/unexpected"
reject gf_transaction_snapshot "$d"
[ -e "$d/transaction.tmp.BAD/unexpected" ]
rm -r "$d/transaction.tmp.BAD"
ln -s "$tmp/original" "$d/transaction.step.tmp.LINK"
reject gf_transaction_snapshot "$d"
[ -L "$d/transaction.step.tmp.LINK" ]
rm "$d/transaction.step.tmp.LINK"
printf x > "$d/transaction.tmp.REGFILE"
reject gf_transaction_snapshot "$d"
[ -f "$d/transaction.tmp.REGFILE" ]
rm "$d/transaction.tmp.REGFILE"
mkdir "$d/transaction.step.tmp.DIR"
reject gf_transaction_snapshot "$d"
[ -d "$d/transaction.step.tmp.DIR" ]
rmdir "$d/transaction.step.tmp.DIR"
echo 'OK: sealed transaction profiles, atomic step records, tamper and interrupted publication refusal'
