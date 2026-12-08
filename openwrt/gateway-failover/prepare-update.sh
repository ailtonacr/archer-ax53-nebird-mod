#!/bin/sh
# Build an offline OpenWrt update tree and a private, one-time rollback backup.
set -eu
[ "$#" -eq 2 ] || {
    echo "usage: $0 EXISTING_STAGING_ROOT PRIVATE_BACKUP_DIR" >&2
    exit 2
}
root=$(CDPATH= cd -- "$1" && pwd)
backup=$(mkdir -p "$2" && CDPATH= cd -- "$2" && pwd)
[ "$root" != / ] && [ "$backup" != / ] && [ "$root" != "$backup" ] || {
    echo "refusing root or identical staging/backup paths" >&2
    exit 2
}
chmod 0700 "$backup"
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)

paths='etc/config/network
etc/config/firewall
etc/ax53-gateway-control/board.conf
etc/ax53-gateway-control/platform.conf
etc/ax53-gateway-control/health-profile.conf
etc/ax53-gateway-control/control.key
etc/init.d/ax53-gateway-control
usr/lib/ax53-gateway-control'

backup_store="$backup/.gateway-failover-backup"
if [ -e "$backup_store" ] || [ -L "$backup_store" ]; then
    [ -d "$backup_store" ] && [ ! -L "$backup_store" ] &&
        [ -f "$backup_store/.complete" ] && [ ! -L "$backup_store/.complete" ] &&
        [ -f "$backup_store/staging-root" ] && [ ! -L "$backup_store/staging-root" ] &&
        [ "$(cat "$backup_store/staging-root")" = "$root" ] || {
        echo "incomplete or unsafe rollback backup exists" >&2
        exit 1
    }
else
    tmp="$backup/.backup.tmp.$$"
    mkdir "$tmp"
    trap 'rm -rf "$tmp"' EXIT HUP INT TERM
    printf '%s\n' "$paths" > "$tmp/manifest"
    printf '%s\n' "$root" > "$tmp/staging-root"
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        [ -e "$root/$path" ] || [ -L "$root/$path" ] || continue
        mkdir -p "$tmp/$(dirname "$path")"
        cp -a "$root/$path" "$tmp/$path"
    done <<EOF
$paths
EOF
    : > "$tmp/.complete"
    mv "$tmp" "$backup_store"
    trap - EXIT HUP INT TERM
fi

sh "$here/install-files.sh" "$root"
for file in "$root/etc/init.d/ax53-gateway-control" \
    "$root/usr/lib/ax53-gateway-control/"*.sh \
    "$root/usr/lib/ax53-gateway-control/www/cgi-bin/"*; do
    [ -f "$file" ] || continue
    case "$file" in *.sh|*/health|*/health-simple) sh -n "$file";; esac
done
test -x "$root/usr/lib/ax53-gateway-control/health-monitor.sh"
test -x "$root/usr/lib/ax53-gateway-control/gf-health"
test -x "$root/usr/lib/ax53-gateway-control/www/cgi-bin/health"
echo "staged OpenWrt health update validated; no live service or UCI was changed"
