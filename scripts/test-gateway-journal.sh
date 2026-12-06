#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/process-lock.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
journal="$tmp/journal"
gf_journal_is "$journal" none
gf_journal_normal_or_absent "$journal"
if gf_journal_stable "$journal"; then exit 1; fi
for state in stable:NORMAL pending:takeover stable:FAILOVER pending:return stable:NORMAL; do
    gf_journal_write "$journal" "$state"
    gf_journal_is "$journal" "$state"
    [ "$(wc -l < "$journal")" -eq 1 ]
done
for value in 'stable:NORMAL\npending:return\n' 'pending:return\nstable:NORMAL\n' 'stable:NORMAL\n\n' 'stable:NORMAL' 'stable:NORMAL\000\n' 'none\n' 'unknown\n' ''; do
    printf '%b' "$value" > "$journal"
    cp "$journal" "$tmp/original"
    if gf_journal_read "$journal"; then exit 1; fi
    if gf_journal_normal_or_absent "$journal"; then exit 1; fi
    if gf_journal_pending "$journal"; then exit 1; fi
    if gf_journal_stable "$journal"; then exit 1; fi
    if gf_journal_write "$journal" stable:NORMAL; then exit 1; fi
    cmp "$tmp/original" "$journal"
done
rm "$journal"
printf 'stable:NORMAL\n' > "$tmp/original"
ln -s "$tmp/original" "$journal"
if gf_journal_read "$journal"; then exit 1; fi
if gf_journal_write "$journal" stable:FAILOVER; then exit 1; fi
gf_journal_is "$tmp/original" stable:NORMAL
rm "$journal"
mkfifo "$journal"
if gf_journal_read "$journal"; then exit 1; fi
rm "$journal"
mkdir "$journal"
if gf_journal_read "$journal"; then exit 1; fi
echo 'OK: exact durable journal, malformed/duplicate/symlink/FIFO refusal, atomic commit'
