#!/bin/sh
# Staging only. Never rewrite live UCI or the normal LuCI service.
set -eu
[ "$#" -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 EXISTING_STAGING_ROOT" >&2; exit 2; }
dest=$(CDPATH= cd -- "$1" && pwd)
[ "$dest" != / ] || { echo "refusing live root" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
lib="$here/../../mods/020-managed-switch-files/usr/lib/gateway-failover"
mkdir -p "$dest/usr/lib/ax53-gateway-control/www/cgi-bin" "$dest/etc/ax53-gateway-control" "$dest/etc/init.d"
cp "$lib/control-profile.sh" "$lib/health-auth.sh" "$lib/platform-l3.sh" "$here/control-runtime.sh" "$here/health-handler.sh" "$dest/usr/lib/ax53-gateway-control/"
cp "$here/health.cgi" "$dest/usr/lib/ax53-gateway-control/www/cgi-bin/health"
cp "$here/ax53-gateway-control.init" "$dest/etc/init.d/ax53-gateway-control"
chmod 0755 "$dest/usr/lib/ax53-gateway-control/www/cgi-bin/health" "$dest/etc/init.d/ax53-gateway-control"
chmod 0700 "$dest/etc/ax53-gateway-control"
