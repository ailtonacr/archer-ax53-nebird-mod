#!/bin/sh
# Host-only fixture; no interface, module or switch writes.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/process-lock.sh"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM
id=12345678-1234-1234-1234-123456789abc
other=87654321-4321-4321-4321-cba987654321
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
gf_boot_id_current >/dev/null
gf_boot_id_current() { printf '%s\n' "$id"; }
gf_boot_id_record "$d/boot"
[ "$(gf_boot_id_read "$d/boot")" = "$id" ]
[ "$(stat -c %a "$d/boot")" = 600 ]
reject gf_boot_id_changed "$d/boot"
printf '%s\n' "$other" > "$d/boot"
gf_boot_id_changed "$d/boot"
printf '%s' "$other" > "$d/boot"
reject gf_boot_id_read "$d/boot"
printf '%s\n%s\n' "$id" "$other" > "$d/boot"
reject gf_boot_id_read "$d/boot"
printf '%s\n' '12345678-1234-1234-1234-123456789ABC' > "$d/boot"
reject gf_boot_id_read "$d/boot"
ln -s "$d/boot" "$d/link"
reject gf_boot_id_read "$d/link"
reject gf_boot_id_record "$d/link"
mkfifo "$d/fifo"
reject gf_boot_id_read "$d/fifo"
reject gf_boot_id_record "$d/fifo"
reject gf_boot_id_read "$d/missing"
echo 'PASS: boot identity assertions'
