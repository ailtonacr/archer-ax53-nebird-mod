#!/bin/sh
# Staging only. Never rewrite live UCI or the normal LuCI service.
set -eu
[ "$#" -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 EXISTING_STAGING_ROOT" >&2; exit 2; }
dest=$(CDPATH= cd -- "$1" && pwd)
[ "$dest" != / ] || { echo "refusing live root" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
lib="$here/../../mods/020-managed-switch-files/usr/lib/gateway-failover"
mkdir -p "$dest/usr/lib/ax53-gateway-control/www/cgi-bin" "$dest/etc/ax53-gateway-control" "$dest/etc/init.d"
cp "$lib/control-profile.sh" "$here/health-auth.sh" "$lib/platform-l3.sh" "$here/control-runtime.sh" "$here/health-legacy-handler.sh" "$here/health-monitor.sh" "$dest/usr/lib/ax53-gateway-control/"
cp "$here/health-profile.conf.example" "$dest/etc/ax53-gateway-control/"
[ ! -L "$dest/etc/ax53-gateway-control/health-profile.conf" ] || {
    echo "refusing symlinked health profile" >&2
    exit 1
}
cp "$here/health.cgi" "$dest/usr/lib/ax53-gateway-control/www/cgi-bin/health"
cp "$here/gf-health-x86_64" "$dest/usr/lib/ax53-gateway-control/gf-health"
# Remove only the superseded, never-deployed candidate CGI from this staging tree.
rm -f "$dest/usr/lib/ax53-gateway-control/www/cgi-bin/health-simple"
cp "$here/ax53-gateway-control.init" "$dest/etc/init.d/ax53-gateway-control"
chmod 0755 "$dest/usr/lib/ax53-gateway-control/www/cgi-bin/health" "$dest/usr/lib/ax53-gateway-control/gf-health" "$dest/usr/lib/ax53-gateway-control/health-monitor.sh" "$dest/etc/init.d/ax53-gateway-control"
chmod 0700 "$dest/etc/ax53-gateway-control"
chmod 0600 "$dest/etc/ax53-gateway-control/health-profile.conf.example"
. "$lib/control-profile.sh"
gf_control_load "$dest/etc/ax53-gateway-control/board.conf" || {
    echo "missing or invalid OpenWrt board.conf in staging root" >&2
    exit 1
}
. "$here/control-runtime.sh"
gf_owrt_health_profile_load "$dest/etc/ax53-gateway-control/health-profile.conf.example" staging || {
    echo "missing or incompatible health pool profile in staging root" >&2
    exit 1
}
if [ -e "$dest/etc/ax53-gateway-control/health-profile.conf" ] ||
    [ -L "$dest/etc/ax53-gateway-control/health-profile.conf" ]; then
    gf_owrt_health_profile_load "$dest/etc/ax53-gateway-control/health-profile.conf" staging || {
        echo "invalid explicit health pool profile in staging root" >&2
        exit 1
    }
fi
